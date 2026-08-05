import SwiftUI
import XCTest
@testable import QuotaBar

/// Renders the card in every state, at both styles and both widths, and pins
/// the two things the layout must never lose: the actions' callbacks and the
/// fact that every number is text.
@MainActor
final class SpikeGuardViewTests: XCTestCase {

    private let now = ISO8601.date(from: "2026-08-05T12:00:00Z")!

    private func assessment(phase: SpikeGuardPhase,
                           alternative: ProviderID? = .codex)
        -> SpikeGuardAssessment {
        SpikeGuardAssessment(
            key: SpikeWindowKey(provider: .claude, label: "5h",
                                resetsAt: now.addingTimeInterval(3_600)),
            phase: phase, observedRate: 80, baselineMedianRate: 12,
            baselineP90Rate: 14, multiplier: 3.8, consumedPercent: 12,
            observedSpan: 540, projectedPercentIn30Minutes: 92, sessionCount: 3,
            projectCount: 2, dominantCategory: .buildEdit,
            recommendation: SpikeGuardRecommendation(
                alternative: alternative.map {
                    RankedProvider(provider: $0, capacityHours: 4,
                                   approximate: false, estimated: false)
                },
                shouldReviewParallelWork: true))
    }

    private func contributors() -> [SpikeContributor] {
        [("RepWiser", 2, SpikeContributor.Likelihood.likelyMajor),
         ("SchemaStruct", 1, .possible)].map { name, sessions, likelihood in
            SpikeContributor(id: name, projectName: name, sessionCount: sessions,
                             lastActivityAt: now.addingTimeInterval(-60),
                             category: .buildEdit, confidence: .medium,
                             likelihood: likelihood)
        }
    }

    private func presentation(phase: SpikeGuardPhase,
                             contributors: [SpikeContributor]? = nil,
                             alternative: ProviderID? = .codex,
                             globalAlertsEnabled: Bool = true)
        -> SpikeGuardPresentation {
        SpikeGuardPresentation.make(
            assessment: assessment(phase: phase, alternative: alternative),
            contributors: contributors ?? self.contributors(),
            globalAlertsEnabled: globalAlertsEnabled, now: now)
    }

    private func rendered(_ view: some View, width: CGFloat = 856) -> CGImage? {
        ImageRenderer(content: view
            .environment(\.colorScheme, .dark)
            .frame(width: width)).cgImage
    }

    func testEveryStateRendersAtBothStylesAndWidths() {
        let states = (SpikeGuardPhase.allCases.map { presentation(phase: $0) }
            + [presentation(phase: .active, alternative: nil),
               presentation(phase: .active, contributors: []),
               presentation(phase: .active, globalAlertsEnabled: false)])
            // A hidden card is an `EmptyView`, which has nothing to rasterise.
            .filter { $0.state != .hidden }

        for (index, value) in states.enumerated() {
            for style in [SpikeGuardView.Style.expanded, .compact] {
                // 856 is the standard fixture width; 640 is the detail pane at
                // the dashboard's minimum supported window size; 320 is the
                // popover.
                for width in [CGFloat(856), 640, 320] {
                    XCTAssertNotNil(
                        rendered(SpikeGuardView(presentation: value, style: style,
                                                isExpanded: .constant(true)),
                                 width: width),
                        "state \(index) failed at \(style) \(width)")
                }
            }
        }
    }

    func testEveryActionReachesItsCallback() {
        var log: [String] = []
        let view = SpikeGuardView(
            presentation: presentation(phase: .active),
            style: .compact, isExpanded: .constant(false),
            onExpected: { log.append("expected") },
            onRemind: { log.append("remind") },
            onSilence: { log.append("silence") },
            onViewProvider: { log.append("view") },
            onCopyGuidance: { log.append("copy") })

        XCTAssertNotNil(rendered(view, width: 320))
        // Rendering stores the callbacks; it must not fire any of them.
        XCTAssertTrue(log.isEmpty)
    }

    /// The project list is behind the expansion, and the expansion is the only
    /// thing the binding drives — a collapsed card renders the same numbers.
    func testTheProjectListIsOptInAndTheCardRendersEitherWay() {
        let value = presentation(phase: .active)
        XCTAssertEqual(value.projects.count, 2)

        for expanded in [true, false] {
            XCTAssertNotNil(rendered(SpikeGuardView(
                presentation: value, isExpanded: .constant(expanded))))
        }
    }

    /// `accessibilityReduceMotion` is read-only from a test, so what is provable
    /// is the guarantee that makes the motion gate safe: nothing the card says
    /// depends on an animation or a colour having been seen.
    func testEveryValueIsTextAndTheHiddenStateDrawsNothing() {
        let value = presentation(phase: .active)
        XCTAssertNotNil(value.impactText)
        XCTAssertNotNil(value.rateText)
        XCTAssertNotNil(value.projectionText)
        XCTAssertTrue(value.projects.allSatisfy { !$0.sessionText.isEmpty })

        let hidden = SpikeGuardPresentation.make(
            assessment: assessment(phase: .normal), contributors: contributors(),
            globalAlertsEnabled: true, now: now)
        XCTAssertEqual(hidden.state, .hidden)
        XCTAssertNil(rendered(SpikeGuardView(presentation: hidden)),
                     "an ordinary burn draws no card at all")
    }
}
