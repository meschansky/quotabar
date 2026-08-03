import SwiftUI

/// Reads the instruction files that load in full on every request.
///
/// `read` is injected so tests render without touching a real file, and so the
/// view itself has no filesystem access of its own.
struct InstructionsView: View {
    let presentation: ContextPresentation
    var read: (URL) -> String? = { try? String(contentsOf: $0, encoding: .utf8) }

    @State private var selected: String?
    @State private var handler: URL?

    private var files: [ContextPresentation.Row] {
        presentation.rows
            .filter { $0.item.kind == .instructions }
            .sorted { $0.item.alwaysTokens > $1.item.alwaysTokens }
    }

    private var current: ContextPresentation.Row? {
        files.first { $0.id == selected } ?? files.first
    }

    var body: some View {
        HStack(spacing: 0) {
            list
            Divider().background(Palette.line.color)
            reader
        }
        .background(Palette.background.color)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Instructions")
                .font(.headline)
                .foregroundStyle(Palette.foreground.color)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

            ForEach(files) { row in
                Button { selected = row.id } label: {
                    HStack(spacing: 8) {
                        ProviderMark(provider: row.item.cli, size: 16,
                                     isSelected: true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.name)
                                .font(.callout)
                                .foregroundStyle(Palette.foreground.color)
                            Text(row.costText)
                                .font(.caption2)
                                .foregroundStyle(Palette.subdued.color)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(row.id == current?.id
                                ? Palette.accent.color.opacity(0.18)
                                : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .frame(width: 230)
        .background(Palette.railBackground.color)
    }

    @ViewBuilder
    private var reader: some View {
        if let current {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(current.item.path.path)
                            .font(.caption)
                            .foregroundStyle(Palette.subdued.color)
                            .textSelection(.enabled)
                        Spacer(minLength: 8)
                        openButton(for: current)
                    }

                    if let body = read(current.item.path) {
                        Text(body)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(Palette.foreground.color)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("This file could not be read.")
                            .font(.callout)
                            .foregroundStyle(Palette.subdued.color)
                    }
                }
                .padding(22)
            }
            .frame(maxWidth: .infinity)
            // Keyed on the selected file's id so switching files re-resolves
            // the handler; resolved here, never in `body`.
            .task(id: current.id) { handler = FileOpener.handler(for: current.item.path) }
        } else {
            VStack {
                Spacer()
                Text("No instruction files found.")
                    .foregroundStyle(Palette.subdued.color)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// The discoverable open gesture for the reader: a trailing button in
    /// the header, since double-click/context-menu on the sidebar row above
    /// is not how anyone finds this feature by accident.
    private func openButton(for row: ContextPresentation.Row) -> some View {
        let title = FileOpener.openTitle(
            handler: handler,
            fileExists: FileManager.default.fileExists(atPath: row.item.path.path))
        let enabled = FileOpener.canOpen(handler: handler)
        return Button {
            guard enabled else { return }
            FileOpener.open(row.item.path)
        } label: {
            Image(systemName: "arrow.up.forward.app")
                .foregroundStyle(enabled ? Palette.foreground.color : Palette.subdued.color)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(title)
        .accessibilityLabel(title)
    }
}
