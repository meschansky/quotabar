import SwiftUI

/// Compact proactive Continuity warning for the menu-bar popover.
struct ContinuityCard: View {
    let suggestion: ContinuitySuggestion
    var onPrepare: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ContinuityPresentation.proactiveHeadline(for: suggestion))
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Palette.foreground.color)
                .fixedSize(horizontal: false, vertical: true)
            Text(ContinuityPresentation.proactiveBody(for: suggestion))
                .font(.system(size: 11))
                .foregroundStyle(Palette.secondary.color)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onPrepare) {
                Text("Prepare handoff")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.accent.color)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Prepare handoff")
            .accessibilityIdentifier("continuity-card-prepare")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(Palette.watch.color.opacity(0.10),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Palette.watch.color.opacity(0.28), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("continuity-proactive-card")
    }
}
