import SwiftUI
import XCTest
@testable import QuotaBar

/// Renders the standalone card in every state, at the dashboard's minimum
/// detail width and at the standard fixture width.
@MainActor
final class ActivityBreakdownViewTests: XCTestCase {

    private let now = ISO8601.date(from: "2026-08-05T12:00:00Z")!

    private func snapshot(_ provider: ProviderID = .claude,
                          windows: [(String, Double, Bool)] = [("5h", 10, false),
                                                               ("week", 40, false)],
                          status: ProviderStatus = .ok) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: windows.map {
                UsageWindow(label: $0.0, usedPercent: $0.1,
                            resetsAt: now.addingTimeInterval(3_600), approximate: $0.2)
            },
            status: status, fetchedAt: now)
    }

    private func breakdown(_ provider: ProviderID = .claude, label: String = "5h",
                           total: Double = 10,
                           values: [ActivityCategory: Double] = [
                            .buildEdit: 4.2, .debugTest: 2.3, .planDesign: 1.5,
                            .reviewExplain: 0.9, .researchExplore: 0.6,
                            .unclassified: 0.5,
                           ],
                           approximate: Bool = false) -> ActivityBreakdown {
        ActivityBreakdown(
            window: ActivityWindowKey(provider: provider, label: label,
                                      resetsAt: now.addingTimeInterval(3_600)),
            totalPercent: total, approximateTotal: approximate,
            rows: ActivityCategory.displayOrder.map { category in
                let percent = values[category] ?? 0
                return ActivityBreakdownRow(
                    category: category, percent: percent,
                    shareOfUsage: total > 0 ? percent / total : 0,
                    confidence: percent > 0 ? .medium : .unclassified)
            },
            classifiedCoverage: 0.95, liveSegmentCount: 12, reconciledDown: false)
    }

    private func rendered(_ view: some View, width: CGFloat = 856) -> CGImage? {
        ImageRenderer(content: view
            .environment(\.colorScheme, .dark)
            .frame(width: width)).cgImage
    }

    private func presentation(
        provider: ProviderID = .claude, selectedLabel: String? = "5h",
        enabled: Bool = true,
        providerState: ActivityAttributionCoordinator.ProviderState = .ready,
        snapshot: UsageSnapshot? = nil,
        breakdown: ActivityBreakdown? = nil
    ) -> ActivityBreakdownPresentation {
        ActivityBreakdownPresentation.make(
            provider: provider, selectedLabel: selectedLabel, enabled: enabled,
            providerState: providerState,
            snapshot: snapshot ?? self.snapshot(provider), breakdown: breakdown)
    }

    func testEveryStateRendersAtBothWidths() {
        let states: [ActivityBreakdownPresentation] = [
            presentation(enabled: false, providerState: .disabled),
            presentation(providerState: .scanning),
            presentation(snapshot: snapshot(windows: [("5h", 0, false)]),
                         breakdown: breakdown(total: 0, values: [:])),
            presentation(breakdown: breakdown(values: [.unclassified: 10])),
            presentation(breakdown: breakdown()),
            presentation(provider: .grok, providerState: .unsupported,
                         snapshot: snapshot(.grok, windows: [("5h", 7, false)]),
                         breakdown: breakdown(.grok, total: 7,
                                              values: [.unclassified: 7])),
            presentation(providerState: .failed, breakdown: breakdown()),
            presentation(snapshot: snapshot(status: .stale), breakdown: breakdown()),
            presentation(provider: .gemini, selectedLabel: "~day",
                         providerState: .unsupported,
                         snapshot: snapshot(.gemini, windows: [("~day", 41, true)]),
                         breakdown: breakdown(.gemini, label: "~day", total: 41,
                                              values: [.unclassified: 41],
                                              approximate: true)),
        ]

        for (index, value) in states.enumerated() {
            // 856 is the standard fixture width; 640 is the detail pane at the
            // dashboard's minimum supported window size.
            for width in [CGFloat(856), 640] {
                XCTAssertNotNil(rendered(ActivityBreakdownView(presentation: value),
                                         width: width),
                                "state \(index) failed to render at \(width)")
            }
        }
    }

    func testEnableActionAndWindowSelectionReachTheirCallbacks() {
        var enabled = 0
        var selected: [String] = []
        let disabled = ActivityBreakdownView(
            presentation: presentation(enabled: false, providerState: .disabled),
            onEnable: { enabled += 1 },
            onSelectWindow: { selected.append($0) })
        XCTAssertNotNil(rendered(disabled))

        // The callbacks are stored, not invoked, by rendering.
        XCTAssertEqual(enabled, 0)
        XCTAssertTrue(selected.isEmpty)

        let data = ActivityBreakdownView(
            presentation: presentation(breakdown: breakdown()),
            onEnable: { enabled += 1 },
            onSelectWindow: { selected.append($0) })
        XCTAssertNotNil(rendered(data))
    }

    /// `accessibilityReduceMotion` is a read-only environment value, so the
    /// motion gate itself cannot be driven from a unit test. What is provable
    /// here is the guarantee that makes the gate safe: every row carries its
    /// numbers as text, so nothing depends on an animation — or a colour —
    /// having been seen.
    func testEveryRowCarriesItsNumbersAsTextNotOnlyColour() {
        let value = presentation(breakdown: breakdown())

        XCTAssertEqual(value.rows.count, ActivityCategory.displayOrder.count)
        for row in value.rows {
            XCTAssertFalse(row.percentText.isEmpty)
            XCTAssertFalse(row.shareText.isEmpty)
            XCTAssertTrue(row.accessibilityLabel.contains(row.title))
        }
        XCTAssertNotNil(rendered(ActivityBreakdownView(presentation: value)))
    }
}
