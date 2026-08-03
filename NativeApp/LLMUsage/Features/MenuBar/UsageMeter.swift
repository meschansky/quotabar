import SwiftUI

/// One window's usage as sixteen segments running cool to warm.
///
/// Segments rather than a plain bar because position alone tells you the zone:
/// you can see "amber territory" without reading the number. The colours are the
/// control panel's, verified against it segment by segment.
struct UsageMeter: View {
    let percent: Double
    var approximate = false
    var height: CGFloat = 10
    var showsDangerLine = true

    var body: some View {
        GeometryReader { geometry in
            let spacing: CGFloat = 2
            let count = CGFloat(Palette.segmentCount)
            let width = max(1, (geometry.size.width - spacing * (count - 1)) / count)

            ZStack(alignment: .leading) {
                HStack(spacing: spacing) {
                    ForEach(Array(Palette.gaugeSegments(percent: percent).enumerated()),
                            id: \.offset) { _, segment in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(segment.color)
                            .frame(width: width, height: height)
                    }
                }
                // An inferred number reads as less solid than a measured one.
                .opacity(approximate ? 0.55 : 1)

                if showsDangerLine {
                    Rectangle()
                        .fill(Palette.over.color.opacity(0.9))
                        .frame(width: 1, height: height + 6)
                        .offset(x: geometry.size.width
                                * CGFloat(Palette.dangerThreshold / 100))
                }
            }
            .frame(height: height + 6)
        }
        .frame(height: height + 6)
        // The row states the number in words; the meter must not repeat it.
        .accessibilityHidden(true)
    }
}
