import SwiftUI

/// A window's consumed capacity, forecast extension, and alert threshold.
/// The containing row already speaks the percentage, so this is decorative.
struct CapacityBar: View {
    let percent: Double
    var projectedPercent: Double?
    var approximate = false
    var height: CGFloat = 12
    var verticalInset: CGFloat = 3
    /// Compatibility bridge until settings are threaded through presentation.
    var threshold = 85.0

    var body: some View {
        GeometryReader { geometry in
            let used = clamped(percent)
            let projected = forecastPercent
            let colour = Palette.zone(percent: percent, threshold: threshold).color

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.white.opacity(Palette.track))
                    .frame(height: trackHeight)
                    .padding(.vertical, verticalInset)

                if let projected {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(colour.opacity(0.26))
                        .frame(width: geometry.size.width * CGFloat(projected / 100),
                               height: trackHeight)
                        .padding(.vertical, verticalInset)
                }

                RoundedRectangle(cornerRadius: 3)
                    .fill(colour)
                    .frame(width: geometry.size.width * CGFloat(used / 100),
                           height: trackHeight)
                    .padding(.vertical, verticalInset)

                Rectangle()
                    .fill(Color.white.opacity(0.30))
                    .frame(width: 1, height: height)
                    .offset(x: geometry.size.width * CGFloat(clamped(threshold) / 100))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private var trackHeight: CGFloat { max(0, height - verticalInset * 2) }

    private var forecastPercent: Double? {
        guard !approximate, let projectedPercent else { return nil }
        return clamped(projectedPercent)
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, 0), 100)
    }
}
