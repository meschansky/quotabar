import AppKit
import SwiftUI

/// The headline answer: what your setup costs before you type.
struct ContextOverviewView: View {
    let presentation: ContextPresentation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(presentation.headline)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(Palette.foreground.color)
                    Text(presentation.subhead)
                        .font(.callout)
                        .foregroundStyle(Palette.subdued.color)
                }

                if let advice = presentation.advisorLine {
                    Text(advice)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Palette.watch.color)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.card.color)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Text("Largest always-loaded items")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.foreground.color)

                ForEach(topRows) { row in
                    ContextRowView(row: row)
                }
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }

    private var topRows: [ContextPresentation.Row] {
        presentation.rows
            .filter { !$0.item.costUnmeasurable }
            .sorted { $0.item.alwaysTokens > $1.item.alwaysTokens }
            .prefix(5)
            .map { $0 }
    }
}

/// One line in any context list. Shared so every page reads identically.
///
/// Double-clicking or using the context menu opens the file in whichever app
/// Launch Services already associates with it. The handler is resolved once
/// in `.task`, never in `body` — this view re-renders on every usage tick,
/// and a computed property would fire a synchronous Launch Services call per
/// row per tick.
struct ContextRowView: View {
    let row: ContextPresentation.Row

    @State private var handler: URL?

    private var fileExists: Bool {
        FileManager.default.fileExists(atPath: row.item.path.path)
    }

    /// All `.mcpServer` rows share one config path, so the label names that
    /// file rather than repeating the same app name on every row.
    private var sharedConfigName: String? {
        guard row.item.kind == .mcpServer else { return nil }
        return (row.item.path.path as NSString).abbreviatingWithTildeInPath
    }

    private var openTitle: String {
        FileOpener.openTitle(handler: handler, fileExists: fileExists,
                             sharedConfigName: sharedConfigName)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProviderMark(provider: row.item.cli, size: 18, isSelected: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Palette.foreground.color)
                if !row.item.detail.isEmpty {
                    Text(row.item.detail)
                        .font(.caption)
                        .foregroundStyle(Palette.subdued.color)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(row.costText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.foreground.color)
                if let last = row.lastUsedText {
                    Text(last)
                        .font(.caption2)
                        .foregroundStyle(Palette.subdued.color)
                }
            }
        }
        .padding(12)
        .background(Palette.card.color)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        // Never the whole row as a Button: a stray click that yanks focus out
        // of a menu-bar popover is the worst outcome available here.
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { openIfPossible() }
        .contextMenu {
            Button(openTitle) { openIfPossible() }
                .disabled(!FileOpener.canOpen(handler: handler))
            Button("Reveal in Finder") { FileOpener.reveal(row.item.path) }
            Button("Copy Path") { copyToPasteboard(row.item.path.path) }
        }
        .help(openTitle)
        .accessibilityAction(named: Text(openTitle)) { openIfPossible() }
        .task { handler = FileOpener.handler(for: row.item.path) }
    }

    private func openIfPossible() {
        guard FileOpener.canOpen(handler: handler) else { return }
        FileOpener.open(row.item.path)
    }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
