import XCTest
@testable import QuotaBar

/// The parser is pure, so it is tested against fixture Markdown without a
/// view. Each MUST construct from the research brief's frequency table gets
/// a case, and each of the five specifically-observed behaviours gets a
/// fixture that would visibly break if the rule behind it were dropped.
final class MarkdownDocumentTests: XCTestCase {

    private func text(_ string: AttributedString) -> String { String(string.characters) }

    private func paragraphText(_ block: MarkdownBlock?) -> String? {
        guard case .paragraph(_, let attr) = block else { return nil }
        return text(attr)
    }

    // MARK: - Frontmatter (both shapes)

    func testFrontmatterIsSplitOffAndKeptSeparately() {
        let source = """
        ---
        name: agents-sdk
        description: Build AI agents.
        ---
        # Title

        Body text.
        """
        let doc = MarkdownDoc.parsing(source)

        XCTAssertEqual(doc.frontmatter.map(\.key), ["name", "description"])
        XCTAssertEqual(doc.frontmatter.map(\.value), ["agents-sdk", "Build AI agents."])

        // The frontmatter must not leak into the body as a broken heading —
        // the very failure mode stripping exists to prevent.
        guard case .heading(_, let level, let headingText)? = doc.blocks.first else {
            return XCTFail("expected a clean H1 as the first body block")
        }
        XCTAssertEqual(level, 1)
        XCTAssertEqual(text(headingText), "Title")
        XCTAssertEqual(paragraphText(doc.blocks.dropFirst().first), "Body text.")
    }

    func testFileWithoutFrontmatterParsesNormally() {
        // Three root files and one skill in the real corpus have no
        // frontmatter at all; the split must be a no-op for them.
        let source = "# Title\n\nBody text.\n"
        let doc = MarkdownDoc.parsing(source)

        XCTAssertTrue(doc.frontmatter.isEmpty)
        guard case .heading(_, _, let headingText)? = doc.blocks.first else {
            return XCTFail("expected a heading")
        }
        XCTAssertEqual(text(headingText), "Title")
    }

    func testUnclosedFrontmatterDelimiterIsTreatedAsBody() {
        // Malformed input (no closing `---`) must not eat the rest of the
        // file as if it were frontmatter.
        let source = "---\nThis is not actually frontmatter.\n"
        let doc = MarkdownDoc.parsing(source)
        XCTAssertTrue(doc.frontmatter.isEmpty)
    }

    // MARK: - MUST constructs (measured frequency table)

    func testHeadingLevelsOneThroughThree() {
        let doc = MarkdownDoc.parsing("# H1\n\n## H2\n\n### H3\n")
        let headings = doc.blocks.compactMap { block -> (Int, String)? in
            guard case .heading(_, let level, let attr) = block else { return nil }
            return (level, text(attr))
        }
        XCTAssertEqual(headings.map(\.0), [1, 2, 3])
        XCTAssertEqual(headings.map(\.1), ["H1", "H2", "H3"])
    }

    func testParagraph() {
        let doc = MarkdownDoc.parsing("A plain paragraph.\n")
        XCTAssertEqual(paragraphText(doc.blocks.first), "A plain paragraph.")
    }

    func testBoldAndInlineCodeSurviveAsRunAttributes() {
        let doc = MarkdownDoc.parsing("Some **bold** and `code` text.\n")
        guard case .paragraph(_, let attr)? = doc.blocks.first else { return XCTFail("expected paragraph") }
        XCTAssertTrue(attr.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        XCTAssertTrue(attr.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }

    func testFencedCodeBlockKeepsLanguageHintAndText() {
        let doc = MarkdownDoc.parsing("```bash\necho hi\n```\n")
        guard case .code(_, let language, let codeText)? = doc.blocks.first else {
            return XCTFail("expected a fenced code block")
        }
        XCTAssertEqual(language, "bash")
        XCTAssertEqual(codeText.trimmingCharacters(in: .whitespacesAndNewlines), "echo hi")
    }

    func testBulletListWithTwoLevelsOfNesting() {
        let source = "- one\n- two\n  - nested\n"
        let doc = MarkdownDoc.parsing(source)
        guard case .list(_, let ordered, let items)? = doc.blocks.first else {
            return XCTFail("expected an unordered list")
        }
        XCTAssertFalse(ordered)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(paragraphText(items[0].blocks.first), "one")

        let nested = items[1].blocks.compactMap { block -> [MarkdownItem]? in
            guard case .list(_, _, let nestedItems) = block else { return nil }
            return nestedItems
        }.first
        XCTAssertEqual(nested?.count, 1)
        XCTAssertEqual(paragraphText(nested?.first?.blocks.first), "nested")
    }

    func testNumberedListOrdinalsAreReal() {
        // "5." must yield listItem(5), not a renumbered 1.
        let doc = MarkdownDoc.parsing("5. five\n6. six\n")
        guard case .list(_, let ordered, let items)? = doc.blocks.first else {
            return XCTFail("expected an ordered list")
        }
        XCTAssertTrue(ordered)
        XCTAssertEqual(items.map(\.ordinal), [5, 6])
    }

    func testPipeTableWithAlignmentAndInlineStyling() {
        let source = """
        | Name | Value |
        |:-----|------:|
        | a | 1 |
        | b | 2 |
        """
        let doc = MarkdownDoc.parsing(source)
        guard case .table(_, let columns, let rows)? = doc.blocks.first else {
            return XCTFail("expected a table")
        }
        guard columns.count == 2 else { return XCTFail("expected 2 columns, got \(columns.count)") }
        XCTAssertEqual(columns[0].alignment, .left)
        XCTAssertEqual(columns[1].alignment, .right)
        guard rows.count == 3 else { return XCTFail("expected a header row plus two data rows, got \(rows.count)") }
        XCTAssertTrue(rows[0].isHeader)
        XCTAssertEqual(rows[0].cells.map { $0.map(text) }, ["Name", "Value"])
    }

    // MARK: - Behaviour 2: blockHTML — drop comments, keep the rest

    func testHTMLCommentIsDroppedNotRenderedAsGarbage() {
        let source = "Some prose.\n\n<!-- CODEGRAPH_START -->\n\nMore prose.\n"
        let doc = MarkdownDoc.parsing(source)

        let rawBlocks = doc.blocks.compactMap { block -> String? in
            guard case .rawHTML(_, let rawText) = block else { return nil }
            return rawText
        }
        XCTAssertTrue(rawBlocks.isEmpty, "an HTML comment must never surface as a visible block")

        let paragraphs = doc.blocks.compactMap { paragraphText($0) }
        XCTAssertEqual(paragraphs, ["Some prose.", "More prose."],
                        "the comment's neighbours must survive untouched")
    }

    func testNonCommentBlockPseudoTagIsKeptLiteralNotDropped() {
        // A block pseudo-tag collapses its whole span, including real prose,
        // into one nil-intent run — blanket-dropping would delete the prose.
        let source = "<Bad>\nNever do this thing.\n</Bad>\n"
        let doc = MarkdownDoc.parsing(source)

        let rawText = doc.blocks.compactMap { block -> String? in
            guard case .rawHTML(_, let rawText) = block else { return nil }
            return rawText
        }.joined()
        XCTAssertTrue(rawText.contains("Never do this thing."),
                      "blanket-dropping blockHTML deletes real instructional prose")
    }

    // MARK: - Behaviour 3: thematicBreak

    func testThematicBreakBecomesRuleWithoutLeakingItsGlyphText() {
        let source = "Before.\n\n---\n\nAfter.\n"
        let doc = MarkdownDoc.parsing(source)

        XCTAssertTrue(doc.blocks.contains { if case .rule = $0 { true } else { false } })

        let leakedGlyph = doc.blocks.contains { block in
            guard case .paragraph(_, let attr) = block else { return false }
            return text(attr).contains("\u{2E3B}")
        }
        XCTAssertFalse(leakedGlyph, "the thematicBreak run's own text (⸻, U+2E3B) must never be rendered")
    }

    // MARK: - Behaviour 4: table cells seated by columnIndex

    func testEmptyTableCellsAreSeatedByColumnIndexNotSequence() {
        let source = "| 1 |  | 3 |\n|---|---|---|\n| a | b | c |\n"
        let doc = MarkdownDoc.parsing(source)
        guard case .table(_, let columns, let rows)? = doc.blocks.first else {
            return XCTFail("expected a table")
        }
        guard columns.count == 3 else { return XCTFail("expected 3 columns, got \(columns.count)") }
        guard let header = rows.first(where: \.isHeader) else { return XCTFail("expected a header row") }
        guard header.cells.count == 3 else { return XCTFail("expected 3 cells, got \(header.cells.count)") }
        XCTAssertEqual(header.cells[0].map(text), "1")
        XCTAssertNil(header.cells[1], "an empty cell must stay nil, not shift the next column left")
        XCTAssertEqual(header.cells[2].map(text), "3")
    }

    func testFullyBlankHeaderRowProducesNoHeaderRowAtAll() {
        let source = "|  |  |\n|---|---|\n| a | b |\n"
        let doc = MarkdownDoc.parsing(source)
        guard case .table(_, _, let rows)? = doc.blocks.first else { return XCTFail("expected a table") }
        XCTAssertFalse(rows.contains(where: \.isHeader),
                        "a fully blank header row must not synthesize a phantom header")
        XCTAssertEqual(rows.count, 1, "only the real data row should remain")
    }

    // MARK: - Behaviour 5: synthetic id must decrement, not use one sentinel

    func testNonAdjacentRawHTMLBlocksGetDistinctDecrementingIDs() {
        let source = """
        <Bad>
        First block.
        </Bad>

        Some prose in between.

        <Bad>
        Second block.
        </Bad>
        """
        let doc = MarkdownDoc.parsing(source)
        let rawBlocks = doc.blocks.compactMap { block -> (id: Int, text: String)? in
            guard case .rawHTML(let id, let rawText) = block else { return nil }
            return (id, rawText)
        }

        guard rawBlocks.count == 2 else {
            return XCTFail("expected exactly 2 raw HTML blocks, got \(rawBlocks.count): non-adjacent HTML blocks must not merge into one")
        }
        XCTAssertTrue(rawBlocks[0].text.contains("First block."))
        XCTAssertTrue(rawBlocks[1].text.contains("Second block."))
        XCTAssertNotEqual(rawBlocks[0].id, rawBlocks[1].id,
                           "a shared sentinel id merges non-adjacent blocks and collides in ForEach")
        XCTAssertTrue(rawBlocks.allSatisfy { $0.id < 0 }, "synthetic ids must be negative")
    }

    // MARK: - Inline-code styling pass

    func testInlineCodeRunsAreColorized() {
        let doc = MarkdownDoc.parsing("Some `code` here.\n")
        guard case .paragraph(_, let attr)? = doc.blocks.first else { return XCTFail("expected paragraph") }
        let codeRun = attr.runs.first { $0.inlinePresentationIntent?.contains(.code) == true }
        XCTAssertEqual(codeRun?.foregroundColor, Palette.accent.color,
                        "inline code must be colorized or it reads as plain monospace text")
    }
}
