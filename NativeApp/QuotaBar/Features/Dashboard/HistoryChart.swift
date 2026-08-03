import Charts
import SwiftUI

/// Line chart of usage history, split into separate series per billing period.
struct HistoryChart: View {
    let series: HistorySeries
    var accessibilityLabel: String = "Usage history"

    var body: some View {
        Group {
            if series.isEmpty {
                Text("Not enough history yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(height: 140)
            } else {
                Chart {
                    ForEach(series.segments) { segment in
                        ForEach(segment.points.indices, id: \.self) { index in
                            let point = segment.points[index]
                            LineMark(
                                x: .value("Time", point.date),
                                y: .value("Used", point.percent)
                            )
                            .foregroundStyle(
                                by: .value("Period", segment.id)
                            )
                        }
                    }
                }
                .chartYScale(domain: 0...100)
                .chartLegend(.hidden)
                .frame(height: 140)
            }
        }
        .accessibilityLabel(accessibilityLabel)
        .modifier(HistoryAccessibilityValue(series: series))
    }
}

/// Applies the peak accessibility value only when the series has data.
private struct HistoryAccessibilityValue: ViewModifier {
    let series: HistorySeries

    func body(content: Content) -> some View {
        if series.isEmpty {
            content
        } else {
            content.accessibilityValue(
                "peak \(Int(series.peak ?? 0)) percent"
            )
        }
    }
}
