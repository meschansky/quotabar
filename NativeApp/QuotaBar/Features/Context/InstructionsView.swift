import SwiftUI

/// Reads the instruction files that load in full on every request.
///
/// `read` is injected so tests render without touching a real file, and so the
/// view itself has no filesystem access of its own.
struct InstructionsView: View {
    let presentation: ContextPresentation
    var read: (URL) -> String? = { try? String(contentsOf: $0, encoding: .utf8) }

    @State private var selected: String?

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
                    Text(current.item.path.path)
                        .font(.caption)
                        .foregroundStyle(Palette.subdued.color)
                        .textSelection(.enabled)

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
}
