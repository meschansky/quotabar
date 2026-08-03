import SwiftUI

/// Horizontal usage bar for a single window. Hidden from VoiceOver because
/// the parent row already speaks the percentage.
struct UsageMeter: View {
    let percent: Double
    let tint: Color
    var approximate: Bool = false

    var body: some View {
        GeometryReader { geometry in
            let fraction = min(max(percent / 100, 0), 1)
            let fillWidth = geometry.size.width * fraction
            let dangerX = geometry.size.width * 0.85

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.primary.opacity(0.12))

                RoundedRectangle(cornerRadius: 3)
                    .fill(tint)
                    .frame(width: fillWidth)
                    .opacity(approximate ? 0.55 : 1)

                Rectangle()
                    .fill(Color.primary.opacity(0.25))
                    .frame(width: 1)
                    .offset(x: dangerX)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}
