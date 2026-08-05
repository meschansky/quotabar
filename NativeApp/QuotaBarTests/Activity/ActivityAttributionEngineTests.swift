import XCTest
@testable import QuotaBar

final class ActivityAttributionEngineTests: XCTestCase {
    private let engine = ActivityAttributionEngine()

    func testOneSegmentReceivesPositiveDeltaAfterUnclassifiedBaseline() {
        let samples = [sample(at: 0, used: 3), sample(at: 60, used: 5)]
        let segment = ActivitySegmentEvidence(
            provider: .claude, startedAt: date(10), endedAt: date(50),
            category: .buildEdit, confidence: .high, usageWeight: 100)

        let slices = engine.allocate(samples: samples, segments: [segment])

        XCTAssertEqual(slices.map(\.category), [.unclassified, .buildEdit])
        XCTAssertEqual(slices.map(\.quotaDelta), [3, 2])
    }

    func testOverlappingWeightedSegmentsSplitDeltaByTheirWeights() {
        let samples = [sample(at: 0, used: 0), sample(at: 60, used: 4)]
        let segments = [
            segment(.buildEdit, weight: 1),
            segment(.debugTest, weight: 3),
        ]

        let slices = engine.allocate(samples: samples, segments: segments)

        XCTAssertEqual(slices.map(\.category), [.buildEdit, .debugTest])
        XCTAssertEqual(slices.map(\.quotaDelta), [1, 3])
    }

    func testMissingWeightMakesOverlappingIntervalUnclassified() {
        let samples = [sample(at: 0, used: 0), sample(at: 60, used: 4)]
        let segments = [segment(.buildEdit, weight: 1), segment(.debugTest, weight: nil)]

        let slices = engine.allocate(samples: samples, segments: segments)

        XCTAssertEqual(slices.map(\.category), [.unclassified])
        XCTAssertEqual(slices.map(\.quotaDelta), [4])
    }

    func testResetTimestampsCreateSeparateAttributionWindows() {
        let samples = [
            sample(at: 0, used: 2, resetAt: date(3_600)),
            sample(at: 60, used: 5, resetAt: date(3_600)),
            sample(at: 120, used: 7, resetAt: date(7_200)),
        ]

        let slices = engine.allocate(samples: samples, segments: [segment(.buildEdit, weight: 1)])

        XCTAssertEqual(slices.map(\.quotaDelta), [2, 3, 7])
        XCTAssertEqual(slices.map(\.window.resetsAt), [date(3_600), date(3_600), date(7_200)])
    }

    func testDownwardCorrectionDoesNotCreateNegativeSlice() {
        let samples = [sample(at: 0, used: 5), sample(at: 60, used: 3)]

        let slices = engine.allocate(samples: samples, segments: [])

        XCTAssertEqual(slices.map(\.quotaDelta), [5])
        XCTAssertTrue(slices.allSatisfy { $0.quotaDelta >= 0 })
    }

    func testLabelsRemainIndependentWhenReconciling() throws {
        let slices = engine.allocate(samples: [
            sample(at: 0, used: 2, label: "5h"), sample(at: 60, used: 4, label: "5h"),
            sample(at: 0, used: 10, label: "week"), sample(at: 60, used: 15, label: "week"),
        ], segments: [segment(.buildEdit, weight: 1)])
        let breakdown = try XCTUnwrap(engine.reconcile(
            snapshot: snapshot(used: 4, label: "5h"), label: "5h", slices: slices))

        XCTAssertEqual(breakdown.rows.map(\.percent), [2, 0, 0, 0, 0, 2])
        XCTAssertEqual(breakdown.totalPercent, 4)
    }

    func testDisplayedRowsUseLargestRemainderAndAddExactlyToTotal() throws {
        let breakdown = engine.reconcile(
            snapshot: snapshot(used: 10), label: "5h",
            slices: slices([3.34, 3.33, 3.33]), liveSegmentCount: 3)
        let value = try XCTUnwrap(breakdown)

        XCTAssertEqual(value.rows.map(\.percent), [3.4, 3.3, 3.3, 0, 0, 0])
        XCTAssertEqual(value.rows.reduce(0) { $0 + $1.percent }, 10, accuracy: 0.0001)
    }

    func testReconciliationScalesOverAttributedUsageDownToVendorTotal() throws {
        let breakdown = try XCTUnwrap(engine.reconcile(
            snapshot: snapshot(used: 10), label: "5h", slices: slices([8, 4])))

        XCTAssertEqual(breakdown.rows.map(\.percent), [6.7, 3.3, 0, 0, 0, 0])
        XCTAssertTrue(breakdown.reconciledDown)
    }

    func testReconciliationIgnoresSlicesFromPriorResetWindow() throws {
        let oldWindow = ActivityWindowKey(provider: .claude, label: "5h", resetsAt: date(3_600))
        let oldSlice = ActivityAttributionSlice(
            intervalStart: date(0), intervalEnd: date(60), window: oldWindow,
            category: .buildEdit, quotaDelta: 5, confidence: .high)
        let currentSnapshot = UsageSnapshot(
            provider: .claude,
            windows: [UsageWindow(label: "5h", usedPercent: 2,
                                  resetsAt: date(7_200), approximate: false)],
            status: .ok, fetchedAt: date(100))

        let breakdown = try XCTUnwrap(engine.reconcile(
            snapshot: currentSnapshot, label: "5h", slices: [oldSlice]))

        XCTAssertEqual(breakdown.rows.map(\.percent), [0, 0, 0, 0, 0, 2])
    }

    func testReconciliationIgnoresNonFiniteDeltasAndBoundsExtremeFiniteInputs() throws {
        let invalidSlices = [
            attributionSlice(.buildEdit, delta: .nan),
            attributionSlice(.debugTest, delta: .infinity),
            attributionSlice(.planDesign, delta: -.infinity),
            attributionSlice(.reviewExplain, delta: -3),
            attributionSlice(.researchExplore, delta: 2),
        ]
        let normal = try XCTUnwrap(engine.reconcile(
            snapshot: snapshot(used: 4), label: "5h", slices: invalidSlices))

        XCTAssertEqual(normal.rows.map(\.percent), [0, 0, 0, 0, 2, 2])
        XCTAssertTrue(normal.rows.allSatisfy { $0.percent.isFinite && $0.percent >= 0 })

        let extreme = try XCTUnwrap(engine.reconcile(
            snapshot: snapshot(used: .greatestFiniteMagnitude), label: "5h",
            slices: [attributionSlice(.buildEdit, delta: .greatestFiniteMagnitude)]))

        XCTAssertTrue(extreme.totalPercent.isFinite)
        XCTAssertTrue(extreme.rows.allSatisfy { $0.percent.isFinite && $0.percent >= 0 })
        XCTAssertEqual(extreme.rows.reduce(0) { $0 + $1.percent }, extreme.totalPercent,
                       accuracy: 0.1)
    }

    func testInvalidOverlapWeightsMakeIntervalUnclassified() {
        for invalidWeight in [0, Double.infinity, Double.nan] {
            let result = engine.allocate(
                samples: [sample(at: 0, used: 0), sample(at: 60, used: 4)],
                segments: [segment(.buildEdit, weight: 1), segment(.debugTest, weight: invalidWeight)])

            XCTAssertEqual(result.map(\.category), [.unclassified])
            XCTAssertEqual(result.map(\.quotaDelta), [4])
        }
    }

    func testLargestRemainderUsesDisplayOrderForEqualFractionTie() throws {
        let breakdown = try XCTUnwrap(engine.reconcile(
            snapshot: snapshot(used: 1), label: "5h",
            slices: [attributionSlice(.buildEdit, delta: 0.25),
                     attributionSlice(.debugTest, delta: 0.25)]))

        XCTAssertEqual(breakdown.rows.map(\.percent), [0.3, 0.2, 0, 0, 0, 0.5])
    }

    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSinceReferenceDate: seconds)
    }

    private func sample(at seconds: TimeInterval, used: Double, label: String = "5h",
                        resetAt: Date? = nil) -> ActivitySample {
        ActivitySample(timestamp: date(seconds), provider: .claude, label: label,
                       usedPercent: used, resetsAt: resetAt)
    }

    private func segment(_ category: ActivityCategory, weight: Double?) -> ActivitySegmentEvidence {
        ActivitySegmentEvidence(provider: .claude, startedAt: date(10), endedAt: date(50),
                                category: category, confidence: .high, usageWeight: weight)
    }

    private func snapshot(used: Double, label: String = "5h") -> UsageSnapshot {
        UsageSnapshot(provider: .claude,
                      windows: [UsageWindow(label: label, usedPercent: used,
                                            resetsAt: nil, approximate: false)],
                      status: .ok, fetchedAt: date(100))
    }

    private func slices(_ deltas: [Double]) -> [ActivityAttributionSlice] {
        zip([.buildEdit, .debugTest, .planDesign], deltas).map { category, delta in
            attributionSlice(category, delta: delta)
        }
    }

    private func attributionSlice(_ category: ActivityCategory, delta: Double) -> ActivityAttributionSlice {
        ActivityAttributionSlice(intervalStart: date(0), intervalEnd: date(60),
                                 window: ActivityWindowKey(provider: .claude, label: "5h",
                                                           resetsAt: nil),
                                 category: category, quotaDelta: delta, confidence: .high)
    }
}
