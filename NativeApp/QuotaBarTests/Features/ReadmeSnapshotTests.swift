import XCTest
import SwiftUI
@testable import QuotaBar

/// Renders the README images from the app's own views.
///
/// A desktop screenshot would be quicker, but it captures whatever the
/// developer's quotas happened to say that afternoon — real usage, real
/// provider states, and a picture nobody can reproduce. Rendering the same
/// SwiftUI the app ships, from fixed fixture data, keeps the images honest,
/// regenerable and free of anyone's account details.
///
/// Skipped unless asked for, so the normal suite stays read-only:
///
///     QUOTABAR_SNAPSHOT_DIR=$PWD/docs/images \
///       xcodebuild test -scheme QuotaBar -only-testing:QuotaBarTests/ReadmeSnapshotTests
@MainActor
final class ReadmeSnapshotTests: XCTestCase {

    /// 2026-08-03 09:00 UTC — fixed, so reruns produce identical pixels.
    private let now = Date(timeIntervalSince1970: 1_785_747_600)

    /// Only the menu bar popover. The dashboard's detail pane is a `ScrollView`,
    /// which `ImageRenderer` draws as an empty rectangle — and reshaping the
    /// app's layout to suit a screenshot would be the wrong way round.
    func testWritesReadmeImages() throws {
        let directory = try outputDirectory()

        try write(
            MenuBarView(presentation: presentation,
                        now: now,
                        lastRefresh: now.addingTimeInterval(-96)),
            to: directory.appendingPathComponent("menu-bar.png")
        )
    }

    // MARK: - Rendering

    private func write(_ view: some View, to url: URL) throws {
        let renderer = ImageRenderer(
            content: view
                .environment(\.colorScheme, .dark)
                .background(Palette.background.color)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(16)
        )
        // Retina, so the text stays legible when GitHub scales the image down.
        renderer.scale = 2

        guard let cgImage = renderer.cgImage else {
            return XCTFail("ImageRenderer produced no image for \(url.lastPathComponent)")
        }
        guard let data = NSBitmapImageRep(cgImage: cgImage)
            .representation(using: .png, properties: [:]) else {
            return XCTFail("could not encode \(url.lastPathComponent) as PNG")
        }
        try data.write(to: url)
    }

    private func outputDirectory() throws -> URL {
        let variable = "QUOTABAR_SNAPSHOT_DIR"
        let path = ProcessInfo.processInfo.environment[variable]
        try XCTSkipIf(path == nil, "set \(variable) to regenerate the README images")

        let url = URL(fileURLWithPath: path!, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Fixture data

    /// Claude about to run dry mid-task, with somewhere better to go. The state
    /// worth showing: a bare percentage would not tell you any of it.
    private var presentation: MenuBarPresentation {
        MenuBarPresentation(
            snapshots: [
                snapshot(.claude, [("5h", 95, 45 * 60.0, false),
                                   ("week", 64, 4 * 86_400.0 + 2 * 3_600.0, false)]),
                snapshot(.codex, [("5h", 12, 2 * 3_600.0, false),
                                  ("week", 28, 5 * 86_400.0, false)]),
                snapshot(.grok, [("week", 34, 3 * 86_400.0, false)]),
                snapshot(.gemini, [("~day", 41, 9 * 3_600.0, true)]),
            ],
            forecasts: [
                .claude: [
                    UsageForecast(label: "5h", usedPercent: 95, rate: 6.5,
                                  resetsAt: now.addingTimeInterval(45 * 60.0),
                                  state: .unsafe, emptyIn: 46 * 60.0, resetIn: 45 * 60.0,
                                  sparePercent: nil, leadTime: 39 * 60.0, safeRate: 4.1),
                    UsageForecast(label: "week", usedPercent: 64, rate: 0.4,
                                  resetsAt: now.addingTimeInterval(4 * 86_400.0 + 2 * 3_600.0),
                                  state: .safe, emptyIn: nil,
                                  resetIn: 4 * 86_400.0 + 2 * 3_600.0,
                                  sparePercent: 30, leadTime: nil, safeRate: 2.1),
                ],
            ],
            advisor: advisor,
            now: now
        )
    }

    private var advisor: AdvisorSummary {
        var summary = AdvisorSummary()
        summary.taskSizes = [.quickFix: 0.4, .feature: 1.6, .longRun: 4.2]
        summary.ranked = [
            RankedProvider(provider: .codex, capacityHours: 9,
                           approximate: false, estimated: false),
            RankedProvider(provider: .grok, capacityHours: 6,
                           approximate: false, estimated: false),
            RankedProvider(provider: .claude, capacityHours: 0.2,
                           approximate: false, estimated: false),
        ]
        summary.readiness = [
            .codex: [.quickFix: .ready, .feature: .ready, .longRun: .notReady],
        ]
        return summary
    }

    private func snapshot(
        _ provider: ProviderID,
        _ windows: [(String, Double, TimeInterval, Bool)]
    ) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            windows: windows.map { label, percent, resetsIn, approximate in
                UsageWindow(label: label, usedPercent: percent,
                            resetsAt: now.addingTimeInterval(resetsIn),
                            approximate: approximate)
            },
            status: .ok,
            fetchedAt: now.addingTimeInterval(-96)
        )
    }
}
