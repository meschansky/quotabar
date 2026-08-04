import Charts
import SwiftUI

/// Usage history as a filled line: the last day at working resolution, or the
/// current billing period against the one before it.
struct HistoryChart: View {
    let series: HistorySeries
    var range: HistoryRange = .day
    var now: Date = Date()
    var accessibilityLabel: String = "Usage history"

    private var visible: HistorySeries { series.within(range, now: now) }

    var body: some View {
        Group {
            if visible.isEmpty {
                emptyState
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    chart
                    legend
                }
            }
        }
        .accessibilityLabel(accessibilityLabel)
        .modifier(HistoryAccessibilityValue(series: visible))
    }

    // MARK: - Chart

    private var chart: some View {
        Chart {
            ForEach(visible.segments) { segment in
                let current = visible.isCurrent(segment)
                ForEach(segment.points.indices, id: \.self) { index in
                    let point = segment.points[index]
                    if current {
                        AreaMark(x: .value("Time", point.date),
                                 y: .value("Used", point.percent))
                            .foregroundStyle(areaGradient)
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Time", point.date),
                             y: .value("Used", point.percent),
                             series: .value("Run", segment.id))
                        .foregroundStyle(current
                                         ? Palette.accent.color
                                         : Palette.tertiary.color.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: current ? 1.8 : 1.5))
                        .interpolationMethod(.monotone)
                    }
            }
            if let last = visible.segments.last?.points.last {
                PointMark(x: .value("Time", last.date),
                          y: .value("Used", last.percent))
                    .foregroundStyle(Palette.accent.color)
                    .symbolSize(36)
            }
        }
        .chartYScale(domain: 0...100)
        .chartXScale(domain: xDomain)
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine().foregroundStyle(Color.white.opacity(0.05))
                AxisValueLabel {
                    Text(value.as(Int.self).map(String.init) ?? "")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(Palette.faint.color)
                }
            }
        }
        .chartXAxis {
            // Three marks, not four: the fourth lands against the y-axis
            // gutter, where its label is clipped to an ellipsis. `fixedSize`
            // then stops any remaining label being truncated rather than
            // simply drawn a little wide.
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    .foregroundStyle(Color.white.opacity(0.07))
                AxisValueLabel {
                    Text(label(for: value))
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .fixedSize()
                        .foregroundStyle(Palette.faint.color)
                }
            }
        }
        .frame(height: 150)
    }

    private var areaGradient: LinearGradient {
        LinearGradient(colors: [Palette.accent.color.opacity(0.35),
                                Palette.accent.color.opacity(0.02)],
                       startPoint: .top, endPoint: .bottom)
    }

    /// The day tab always spans a full 24 hours, so a quiet morning reads as
    /// quiet rather than being stretched to fill the axis.
    private var xDomain: ClosedRange<Date> {
        guard range == .day else {
            let dates = visible.segments.flatMap(\.points).map(\.date)
            guard let first = dates.min(), let last = dates.max(), first < last
            else {
                let anchor = dates.first ?? now
                return anchor.addingTimeInterval(-3_600)...anchor
                    .addingTimeInterval(3_600)
            }
            return first...last
        }
        return now.addingTimeInterval(-86_400)...now
    }

    private func label(for value: AxisValue) -> String {
        guard let date = value.as(Date.self) else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = range == .day ? "h a" : "d MMM"
        return formatter.string(from: date)
    }

    // MARK: - Legend and empty state

    private var legend: some View {
        HStack(spacing: 16) {
            if range == .day {
                legendItem(Palette.accent.color, "today · while in use")
            } else {
                if visible.segments.count > 1 {
                    legendItem(Palette.tertiary.color.opacity(0.55),
                               "previous period")
                }
                legendItem(Palette.accent.color, "current period")
            }
        }
    }

    private func legendItem(_ colour: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Capsule()
                .fill(colour)
                .frame(width: 8, height: 2)
            Text(text)
                .font(.system(size: 10))
                .foregroundStyle(Palette.faint.color)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }

    /// Says why it is empty rather than drawing a flat zero line, which would
    /// read as a measured day of no usage.
    private var emptyState: some View {
        VStack(spacing: 6) {
            Text("Not enough history yet")
                .font(.system(size: 12))
                .foregroundStyle(Palette.tertiary.color)
            Text("QuotaBar charts usage once it has a full day of samples.")
                .font(.system(size: 11))
                .foregroundStyle(Palette.faint.color)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
    }
}

/// Applies the peak accessibility value only when the series has data.
private struct HistoryAccessibilityValue: ViewModifier {
    let series: HistorySeries

    func body(content: Content) -> some View {
        if let peakText = series.peakText {
            content.accessibilityValue(peakText)
        } else {
            content
        }
    }
}
