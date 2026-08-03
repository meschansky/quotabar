import SwiftUI

/// Every item of one kind, filterable by CLI.
struct ContextListView: View {
    let presentation: ContextPresentation
    let kind: ContextKind
    let title: String

    @State private var cli: ProviderID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Palette.foreground.color)

                HStack(spacing: 8) {
                    chip(nil, label: "All")
                    ForEach(ProviderID.allCases, id: \.self) { id in
                        chip(id, label: id.displayName)
                    }
                }

                if rows.isEmpty {
                    Text("Nothing of this kind is configured.")
                        .font(.callout)
                        .foregroundStyle(Palette.subdued.color)
                        .padding(.top, 8)
                } else {
                    ForEach(rows) { ContextRowView(row: $0) }
                }
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }

    private var rows: [ContextPresentation.Row] {
        presentation.rows
            .filter { $0.item.kind == kind }
            .filter { cli == nil || $0.item.cli == cli }
            .sorted { $0.name < $1.name }
    }

    private func chip(_ id: ProviderID?, label: String) -> some View {
        let selected = cli == id
        return Button { cli = id } label: {
            Text(label)
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected
                                 ? Palette.background.color
                                 : Palette.subdued.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? Palette.accent.color : Palette.card.color)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
