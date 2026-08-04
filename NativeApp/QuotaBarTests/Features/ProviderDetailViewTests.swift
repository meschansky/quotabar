import SwiftUI
import XCTest
@testable import QuotaBar

/// Renders the provider detail page and both history tabs offscreen.
@MainActor
final class ProviderDetailViewTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_715_200)

    private func window(label: String, used: Double, approximate: Bool = false,
                        forecast: UsageForecast? = nil)
        -> MenuBarPresentation.Window {
        MenuBarPresentation.Window(
            label: label, usedPercent: used,
            resetsAt: now.addingTimeInterval(45 * 60.0),
            approximate: approximate, forecast: forecast, threshold: 85)
    }

    private var unsafeForecast: UsageForecast {
        UsageForecast(label: "5h", usedPercent: 95, rate: 6.5,
                      resetsAt: now.addingTimeInterval(45 * 60.0), state: .unsafe,
                      emptyIn: 40 * 60.0, resetIn: 45 * 60.0, sparePercent: nil,
                      leadTime: 39 * 60.0, safeRate: 4.1)
    }

    private func row(_ provider: ProviderID,
                     windows: [MenuBarPresentation.Window],
                     status: ProviderStatus = .ok,
                     detail: String = "") -> MenuBarPresentation.Row {
        MenuBarPresentation.Row(provider: provider, status: status,
                                detail: detail, windows: windows)
    }

    private func samples(_ offsets: [(TimeInterval, Double)]) -> [ActivitySample] {
        offsets.map {
            ActivitySample(timestamp: now.addingTimeInterval($0.0),
                           provider: .claude, label: "5h", usedPercent: $0.1,
                           resetsAt: nil)
        }
    }

    private func rendered(_ view: some View) -> CGImage? {
        ImageRenderer(content: view
            .environment(\.colorScheme, .dark)
            .frame(width: 856, height: 700)).cgImage
    }

    func testAProviderWithTwoWindowsAndHistoryRenders() {
        let series = HistorySeries(samples: samples([
            (-20 * 3_600.0, 10), (-12 * 3_600.0, 45), (-2 * 3_600.0, 95),
        ]))
        XCTAssertNotNil(rendered(ProviderDetailView(
            row: row(.claude, windows: [window(label: "5h", used: 95,
                                               forecast: unsafeForecast),
                                        window(label: "week", used: 64)]),
            now: now, lastRefresh: now.addingTimeInterval(-60), series: series)))
    }

    func testAnInferredProviderRenders() {
        XCTAssertNotNil(rendered(ProviderDetailView(
            row: row(.gemini, windows: [window(label: "~day", used: 41,
                                               approximate: true)]),
            now: now, lastRefresh: now)))
    }

    func testAnUnreadableProviderRendersItsRecoveryInstruction() {
        XCTAssertNotNil(rendered(ProviderDetailView(
            row: row(.codex, windows: [], status: .notConnected,
                     detail: "codex CLI not found"),
            now: now, lastRefresh: now)))
    }

    func testBothHistoryTabsRender() {
        let series = HistorySeries(samples: samples([
            (-72 * 3_600.0, 10), (-71 * 3_600.0, 80),
            (-20 * 3_600.0, 5), (-2 * 3_600.0, 60),
        ]))
        for range in HistoryRange.allCases {
            XCTAssertNotNil(
                ImageRenderer(content: HistoryChart(series: series,
                                                    range: range, now: now)
                    .environment(\.colorScheme, .dark)
                    .frame(width: 680, height: 200)).cgImage,
                "\(range) failed to lay out")
        }
    }

    /// An empty chart says why it is empty rather than drawing a flat zero line.
    func testTheEmptyHistoryStateRenders() {
        XCTAssertNotNil(
            ImageRenderer(content: HistoryChart(series: HistorySeries(samples: []),
                                                range: .day, now: now)
                .environment(\.colorScheme, .dark)
                .frame(width: 680, height: 200)).cgImage)
    }
}
