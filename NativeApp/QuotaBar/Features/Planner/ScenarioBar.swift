import SwiftUI

/// A hypothetical run of quota, drawn so it can never be mistaken for an
/// observation.
///
/// `CapacityBar`'s translucent ghost means "this is what the forecast says will
/// happen". A what-if has not happened and may never; borrowing that treatment
/// would launder a guess into a measurement. So the projected span here is
/// dashed — a convention that survives greyscale, colour-blind viewing and a
/// screenshot pasted into a ticket.
struct ScenarioBar: View {
    /// Where the window stands now. Nil when nothing could be read.
    let currentPercent: Double?
    /// Where it would stand when the task ends. Nil when unprojectable.
    let projectedPercent: Double?
    var threshold = UsageThresholds.warningPercent
    /// 0…1 along the bar, when a reset lands inside the task.
    var crossesResetAtFraction: Double?
    var height: CGFloat = 14
    var verticalInset: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let current = clamped(currentPercent ?? 0)
            let projected = projectedPercent.map(clamped)
            // Two zones, not one: where the user stands now, and where this
            // scenario would take them. Painting the current span in the
            // projected colour would say they are already in the red when they
            // are not — the whole point is to show the crossing.
            let currentTint = Palette.zone(percent: current,
                                           threshold: threshold).color
            let tint = Palette.zone(percent: projected ?? current,
                                    threshold: threshold).color

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.white.opacity(Palette.track))
                    .frame(height: trackHeight)
                    .padding(.vertical, verticalInset)

                // Where the projection would reach: outlined, not filled solid.
                if let projected, projected > current {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(tint.opacity(0.18))
                        .frame(width: width * CGFloat(projected / 100),
                               height: trackHeight)
                        .overlay {
                            RoundedRectangle(cornerRadius: 3)
                                .strokeBorder(
                                    tint.opacity(0.9),
                                    style: StrokeStyle(lineWidth: 1,
                                                       dash: [3, 3]))
                                .frame(width: width * CGFloat(projected / 100),
                                       height: trackHeight)
                        }
                        .padding(.vertical, verticalInset)
                }

                if currentPercent != nil {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(currentTint.opacity(0.55))
                        .frame(width: width * CGFloat(current / 100),
                               height: trackHeight)
                        .padding(.vertical, verticalInset)
                }

                if let fraction = crossesResetAtFraction {
                    Rectangle()
                        .fill(Palette.accent.color)
                        .frame(width: 1, height: height)
                        .offset(x: width * CGFloat(min(max(fraction, 0), 1)))
                }

                Rectangle()
                    .fill(Color.white.opacity(0.30))
                    .frame(width: 1, height: height)
                    .offset(x: width * CGFloat(clamped(threshold) / 100))
            }
        }
        .frame(height: height)
        // The row states both numbers in words.
        .accessibilityHidden(true)
    }

    private var trackHeight: CGFloat { max(0, height - verticalInset * 2) }

    private func clamped(_ value: Double) -> Double { min(max(value, 0), 100) }
}
