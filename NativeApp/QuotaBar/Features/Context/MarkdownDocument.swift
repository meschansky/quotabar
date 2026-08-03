import Foundation
import SwiftUI

/// A parsed instructions file: a leading YAML frontmatter block, kept
/// separate rather than dropped — a skill's `name`/`description` there is
/// precisely the part loaded into every request's context, which is what
/// this whole feature exists to make visible — plus the Markdown body's
/// block structure, built once from Foundation's own parser
/// (`AttributedString(markdown:)`) rather than rendered as raw text.
///
/// `Sendable` so a parse can run in `.task(id:)` off the main actor and the
/// result cached; see `InstructionsView`.
struct MarkdownDoc: Sendable {
    /// Empty when the source had no frontmatter block. Order preserved from
    /// the source.
    var frontmatter: [(key: String, value: String)]
    var blocks: [MarkdownBlock]
}

/// One block-level element. `id` is `PresentationIntent.IntentType.identity`
/// for real blocks — unique per instance document-wide, but not monotonic in
/// run order — or a private decrementing counter for a nil-intent run that
/// isn't an HTML comment (see `MarkdownBlocks.leaves`).
indirect enum MarkdownBlock: Identifiable, Sendable {
    case heading(id: Int, level: Int, text: AttributedString)
    case paragraph(id: Int, text: AttributedString)
    case code(id: Int, language: String?, text: String)
    case list(id: Int, ordered: Bool, items: [MarkdownItem])
    case quote(id: Int, blocks: [MarkdownBlock])
    case table(id: Int, columns: [PresentationIntent.TableColumn], rows: [MarkdownRow])
    case rule(id: Int)
    /// A non-comment nil-intent block (e.g. a pseudo-tag like `<Bad>...`
    /// wrapping real prose): rendered literally rather than dropped.
    case rawHTML(id: Int, text: String)

    var id: Int {
        switch self {
        case .heading(let id, _, _), .paragraph(let id, _), .code(let id, _, _),
             .list(let id, _, _), .quote(let id, _), .table(let id, _, _),
             .rule(let id), .rawHTML(let id, _):
            return id
        }
    }
}

struct MarkdownItem: Identifiable, Sendable {
    let id: Int
    let ordinal: Int
    let blocks: [MarkdownBlock]
}

/// Always `columns.count` wide. A `nil` cell is one Foundation emitted no
/// run for at all — an empty table cell produces nothing, not an empty run
/// (see `MarkdownBlocks.buildRow`).
struct MarkdownRow: Identifiable, Sendable {
    let id: Int
    let isHeader: Bool
    let cells: [AttributedString?]
}

// MARK: - Frontmatter

/// Splits a leading YAML frontmatter block off before the source ever
/// reaches the Markdown parser. Left in place, `---\nname: x\n---` parses as
/// a `thematicBreak` followed by a setext H2 containing the raw YAML —
/// wrecking the majority of real instruction files (45 of 49 in the
/// corpus this was measured against begin with `---`).
///
/// This is deliberately not a YAML parser: it reads simple `key: value`
/// lines, which is everything the corpus's frontmatter (`name`,
/// `description`, occasional nested `metadata:`) actually contains.
/// Indented continuation lines are appended to the previous value rather
/// than parsed as structure.
enum MarkdownFrontmatter {
    static func split(_ source: String) -> (pairs: [(key: String, value: String)], body: String) {
        guard source.hasPrefix("---\n") else { return ([], source) }
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        // No closing delimiter: treat the whole thing as body rather than
        // silently eating content that only looked like frontmatter.
        guard lines.first == "---", let close = lines.dropFirst().firstIndex(of: "---") else {
            return ([], source)
        }
        let body = lines[(close + 1)...].joined(separator: "\n")
        return (parsePairs(lines[1..<close]), body)
    }

    private static func parsePairs(_ lines: ArraySlice<Substring>) -> [(key: String, value: String)] {
        var pairs: [(key: String, value: String)] = []
        for raw in lines {
            if raw.isEmpty { continue }
            if !raw.hasPrefix(" "), !raw.hasPrefix("\t"), let colon = raw.firstIndex(of: ":") {
                let key = String(raw[..<colon]).trimmingCharacters(in: .whitespaces)
                var value = String(raw[raw.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                    value = String(value.dropFirst().dropLast())
                }
                pairs.append((key, value))
            } else if !pairs.isEmpty {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { continue }
                let last = pairs[pairs.count - 1]
                pairs[pairs.count - 1] = (last.key, last.value.isEmpty ? trimmed : "\(last.value) \(trimmed)")
            }
        }
        return pairs
    }
}

// MARK: - Parsing entry point

extension MarkdownDoc {
    /// Parses one instructions file. Pure and safe to call off the main
    /// actor.
    static func parsing(_ source: String, baseURL: URL? = nil) -> MarkdownDoc {
        let (pairs, body) = MarkdownFrontmatter.split(source)

        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .full
        options.failurePolicy = .returnPartiallyParsedIfPossible

        guard let attributed = try? AttributedString(markdown: body, options: options, baseURL: baseURL) else {
            // Not observed across the corpus under the partial-parse policy,
            // but if it ever throws, fall back to one monospaced block
            // rather than an empty pane.
            return MarkdownDoc(frontmatter: pairs, blocks: [.code(id: 0, language: nil, text: body)])
        }

        let nodes = MarkdownBlocks.tree(MarkdownBlocks.leaves(of: attributed))
        return MarkdownDoc(frontmatter: pairs, blocks: nodes.map(MarkdownBlocks.buildBlock))
    }
}

// MARK: - Runs -> tree -> blocks
//
// Two verified facts do all the work: `components` is ordered innermost ->
// outermost, and `identity` is unique per block instance document-wide (not
// monotonic in run order — compare it, never sort by it).
enum MarkdownBlocks {

    struct Leaf {
        var kind: PresentationIntent.Kind
        var identity: Int
        var ancestors: [PresentationIntent.IntentType]  // outermost -> innermost
        var text: AttributedString
        var isRawHTML: Bool
    }

    indirect enum Node {
        case leaf(Leaf)
        case container(PresentationIntent.IntentType, [Node])
    }

    // MARK: Pass 1 — runs to leaves

    static func leaves(of s: AttributedString) -> [Leaf] {
        var out: [Leaf] = []
        // Decrements per nil-intent block. A shared sentinel (e.g. Int.min)
        // would merge every such block in the file into one id, which both
        // merges non-adjacent blocks and collides in `ForEach`.
        var syntheticID = -1
        for run in s.runs {
            let comps = run.presentationIntent?.components ?? []
            let slice = colorizeInlineCode(AttributedString(s[run.range]))
            guard let innermost = comps.first else {
                let raw = String(slice.characters)
                // Drop only HTML comments; a block pseudo-tag can wrap real
                // instructional prose and must survive as literal text.
                if raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<!--") { continue }
                out.append(Leaf(kind: .paragraph, identity: syntheticID, ancestors: [],
                                 text: slice, isRawHTML: true))
                syntheticID -= 1
                continue
            }
            if var last = out.last, last.identity == innermost.identity, !last.isRawHTML {
                last.text.append(slice)
                out[out.count - 1] = last
            } else {
                out.append(Leaf(kind: innermost.kind, identity: innermost.identity,
                                 ancestors: Array(comps.dropFirst().reversed()), text: slice,
                                 isRawHTML: false))
            }
        }
        return out
    }

    /// Inline code is the corpus's most common construct (4,430 occurrences)
    /// and Foundation gives it monospace only — colour it here, once, at
    /// build time rather than in `body`.
    private static func colorizeInlineCode(_ text: AttributedString) -> AttributedString {
        var result = text
        let codeRanges = result.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
        for range in codeRanges { result[range].foregroundColor = Palette.accent.color }
        return result
    }

    // MARK: Pass 2 — leaves to tree

    static func tree(_ ls: [Leaf]) -> [Node] {
        var roots: [Node] = []
        func insert(_ nodes: inout [Node], _ path: ArraySlice<PresentationIntent.IntentType>, _ leaf: Leaf) {
            guard let head = path.first else { nodes.append(.leaf(leaf)); return }
            if case .container(let it, var kids)? = nodes.last, it.identity == head.identity {
                insert(&kids, path.dropFirst(), leaf)
                nodes[nodes.count - 1] = .container(it, kids)
            } else {
                var kids: [Node] = []
                insert(&kids, path.dropFirst(), leaf)
                nodes.append(.container(head, kids))
            }
        }
        for l in ls { insert(&roots, l.ancestors[...], l) }
        return roots
    }

    // MARK: Pass 3 — nodes to MarkdownBlock

    static func buildBlock(_ node: Node) -> MarkdownBlock {
        switch node {
        case .leaf(let leaf): buildLeafBlock(leaf)
        case .container(let intent, let kids): buildContainerBlock(intent, kids)
        }
    }

    private static func buildLeafBlock(_ leaf: Leaf) -> MarkdownBlock {
        if leaf.isRawHTML { return .rawHTML(id: leaf.identity, text: String(leaf.text.characters)) }
        switch leaf.kind {
        case .header(let level):
            return .heading(id: leaf.identity, level: level, text: leaf.text)
        case .codeBlock(let language):
            return .code(id: leaf.identity, language: language, text: String(leaf.text.characters))
        case .thematicBreak:
            // The run's own text is the "⸻" glyph (U+2E3B); discarded here —
            // the view draws a `Divider()` instead.
            return .rule(id: leaf.identity)
        default:
            // `.paragraph` is the common real case here. The remaining
            // kinds are container kinds that should never surface as a bare
            // leaf; if the parser ever surprises us, degrade to a plain
            // paragraph rather than lose the text.
            return .paragraph(id: leaf.identity, text: leaf.text)
        }
    }

    private static func buildContainerBlock(_ intent: PresentationIntent.IntentType, _ kids: [Node]) -> MarkdownBlock {
        switch intent.kind {
        case .blockQuote:
            return .quote(id: intent.identity, blocks: kids.map(buildBlock))
        case .orderedList, .unorderedList:
            let ordered = intent.kind == .orderedList
            let items = kids.compactMap { kid -> MarkdownItem? in
                guard case .container(let itemIntent, let itemKids) = kid,
                      case .listItem(let ordinal) = itemIntent.kind else { return nil }
                return MarkdownItem(id: itemIntent.identity, ordinal: ordinal, blocks: itemKids.map(buildBlock))
            }
            return .list(id: intent.identity, ordered: ordered, items: items)
        case .table(let columns):
            return .table(id: intent.identity, columns: columns, rows: buildRows(kids, columnCount: columns.count))
        default:
            // header/paragraph/codeBlock/thematicBreak/tableCell never
            // appear as containers in practice; fall back rather than drop
            // the text if the parser ever surprises us.
            return .paragraph(id: intent.identity, text: joinedText(kids))
        }
    }

    /// A fully blank header row emits no `tableHeaderRow` at all, so the
    /// header row is only added when Foundation actually produced one.
    private static func buildRows(_ kids: [Node], columnCount: Int) -> [MarkdownRow] {
        var header: MarkdownRow?
        var rows: [MarkdownRow] = []
        for kid in kids {
            guard case .container(let rowIntent, let rowKids) = kid else { continue }
            switch rowIntent.kind {
            case .tableHeaderRow:
                header = buildRow(id: rowIntent.identity, isHeader: true, kids: rowKids, columnCount: columnCount)
            case .tableRow:
                rows.append(buildRow(id: rowIntent.identity, isHeader: false, kids: rowKids, columnCount: columnCount))
            default:
                continue
            }
        }
        return header.map { [$0] + rows } ?? rows
    }

    /// Seats cells by `columnIndex`, never by sequence: an empty cell emits
    /// no run at all, so placing by sequence would shift every column right
    /// of a blank cell.
    private static func buildRow(id: Int, isHeader: Bool, kids: [Node], columnCount: Int) -> MarkdownRow {
        var cells = [AttributedString?](repeating: nil, count: columnCount)
        for kid in kids {
            guard case .leaf(let leaf) = kid, case .tableCell(let column) = leaf.kind,
                  column >= 0, column < columnCount else { continue }
            cells[column] = leaf.text
        }
        return MarkdownRow(id: id, isHeader: isHeader, cells: cells)
    }

    private static func joinedText(_ nodes: [Node]) -> AttributedString {
        var result = AttributedString()
        for node in nodes {
            switch node {
            case .leaf(let leaf): result.append(leaf.text)
            case .container(_, let kids): result.append(joinedText(kids))
            }
        }
        return result
    }
}
