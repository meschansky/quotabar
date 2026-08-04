import SwiftUI

/// Renders a parsed instructions file: the frontmatter metadata block (when
/// present), set apart because it's the part loaded into every request
/// regardless of whether the rest of the file is ever read, followed by the
/// Markdown body.
///
/// Pure presentation over an already-built `MarkdownDoc` — no file I/O, no
/// parsing. `LazyVStack` at the top level per the measured performance
/// profile (the largest real file is 2,341 runs); nested blocks inside list
/// items and quotes render eagerly since they're small.
struct MarkdownView: View {
    let doc: MarkdownDoc

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !doc.frontmatter.isEmpty {
                frontmatterCard
            }
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(doc.blocks) { MarkdownBlockView(block: $0) }
            }
        }
    }

    private var frontmatterCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Always loaded")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Palette.subdued.color)
            ForEach(Array(doc.frontmatter.enumerated()), id: \.offset) { _, pair in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(pair.key)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.accent.color)
                    Text(pair.value)
                        .font(.caption)
                        .foregroundStyle(Palette.foreground.color)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Palette.card.color)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.line.color))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .heading(_, let level, let text):
            Text(text)
                .font(headingFont(level))
                .foregroundStyle(Palette.foreground.color)
        case .paragraph(_, let text):
            Text(text)
                .font(.body)
                .foregroundStyle(Palette.foreground.color)
        case .code(_, _, let text):
            codeBlock(text)
        case .list(_, let ordered, let items):
            listBlock(ordered: ordered, items: items)
        case .quote(_, let blocks):
            quoteBlock(blocks)
        case .table(_, let columns, let rows):
            tableBlock(columns: columns, rows: rows)
        case .rule:
            Divider().background(Palette.line.color)
        case .rawHTML(_, let text):
            Text(text)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(Palette.foreground.color)
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        default: .headline  // clamps h3 and the rare h4 to one style
        }
    }

    private func codeBlock(_ text: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(Palette.foreground.color)
                // Box-drawing ASCII diagrams must stay unwrapped to align.
                .fixedSize(horizontal: true, vertical: false)
                .padding(10)
        }
        .background(Palette.card.color)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line.color))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func listBlock(ordered: Bool, items: [MarkdownItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                HStack(alignment: .top, spacing: 6) {
                    Text(ordered ? "\(item.ordinal)." : "\u{2022}")
                        .foregroundStyle(Palette.subdued.color)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(item.blocks) { MarkdownBlockView(block: $0) }
                    }
                }
            }
        }
    }

    private func quoteBlock(_ blocks: [MarkdownBlock]) -> some View {
        HStack(spacing: 8) {
            Rectangle().fill(Palette.line.color).frame(width: 3)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks) { MarkdownBlockView(block: $0) }
            }
        }
    }

    private func tableBlock(columns: [PresentationIntent.TableColumn], rows: [MarkdownRow]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(columns.indices), id: \.self) { column in
                            Text(row.cells[column] ?? AttributedString())
                                .font(row.isHeader ? .callout.weight(.semibold) : .callout)
                                .foregroundStyle(Palette.foreground.color)
                                .frame(minWidth: 80, alignment: alignment(for: columns[column]))
                                .padding(6)
                        }
                    }
                    Divider().background(Palette.line.color)
                }
            }
        }
        .background(Palette.card.color)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line.color))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func alignment(for column: PresentationIntent.TableColumn) -> Alignment {
        switch column.alignment {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        @unknown default: .leading
        }
    }
}
