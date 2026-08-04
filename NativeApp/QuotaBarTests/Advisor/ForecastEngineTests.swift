import XCTest
@testable import QuotaBar

final class ForecastEngineTests: XCTestCase {

    private let engine = ForecastEngine()

    // MARK: - Golden parity

    func testForecastsMatchTheReferenceImplementation() throws {
        let cases = try loadAdvisorCases().forecast
        XCTAssertFalse(cases.isEmpty)
        for testCase in cases {
            let got = engine.forecast(window: testCase.window,
                                      samples: testCase.samples,
                                      now: testCase.now,
                                      previousState: testCase.previousState)
            let want = testCase.expected
            XCTAssertEqual(got.state, want.state, testCase.name)
            XCTAssertEqual(got.label, want.label, testCase.name)
            assertClose(got.usedPercent, want.usedPercent, "\(testCase.name): usedPercent")
            assertClose(got.rate, want.rate, "\(testCase.name): rate")
            assertClose(got.emptyIn, want.emptyIn, "\(testCase.name): emptyIn")
            assertClose(got.resetIn, want.resetIn, "\(testCase.name): resetIn")
            assertClose(got.sparePercent, want.sparePercent, "\(testCase.name): sparePercent")
            assertClose(got.leadTime, want.leadTime, "\(testCase.name): leadTime")
            assertClose(got.safeRate, want.safeRate, "\(testCase.name): safeRate")
            XCTAssertEqual(got.resetsAt, want.resetsAt, testCase.name)
        }
    }

    // MARK: - Constants

    func testConstantsMatchTheReference() {
        XCTAssertEqual(ForecastEngine.resetDrop, 5.0)
        XCTAssertEqual(ForecastEngine.resetAdvance, 60)
        XCTAssertEqual(ForecastEngine.minimumSpan, 15 * 60.0)
        XCTAssertEqual(ForecastEngine.tightMargin, 30 * 60.0)
        XCTAssertEqual(ForecastEngine.idleRate, 0.05)
        XCTAssertEqual(ForecastEngine.defaultLookback, 6 * 3600)
        XCTAssertEqual(ForecastEngine.lookbackByLabel["5h"], 90 * 60.0)
        XCTAssertEqual(ForecastEngine.lookbackByLabel["week"], 24 * 3600)
        XCTAssertEqual(ForecastEngine.lookbackByLabel["opus"], 24 * 3600)
        XCTAssertEqual(UsageThresholds.warningPercent, 90)
        XCTAssertEqual(UsageThresholds.rearmPercent, 85)
        XCTAssertEqual(UsageThresholds.switchHotPercent, 85)
        XCTAssertEqual(UsageThresholds.switchCoolPercent, 40)
        XCTAssertEqual(UsageThresholds.resetMatch, 300)
    }

    // MARK: - Reset detection

    private func sample(_ offset: TimeInterval, _ pct: Double,
                        reset: TimeInterval? = nil) -> ActivitySample {
        ActivitySample(timestamp: Date(timeIntervalSince1970: offset),
                       provider: .claude, label: "5h", usedPercent: pct,
                       resetsAt: reset.map { Date(timeIntervalSince1970: $0) })
    }

    func testADropOverFivePointsStartsANewPeriod() {
        let samples = [sample(0, 60), sample(600, 70), sample(1200, 4), sample(1800, 9)]
        XCTAssertEqual(engine.samplesSinceReset(samples).map(\.usedPercent), [4, 9])
    }

    func testADropOfExactlyFivePointsIsNotAReset() {
        // Python compares `cur < prev - 5`, so five points exactly is wobble.
        let samples = [sample(0, 60), sample(600, 55)]
        XCTAssertEqual(engine.samplesSinceReset(samples).count, 2)
    }

    func testResetsAtAdvancingIsAResetEvenWithoutADrop() {
        let samples = [sample(0, 30, reset: 5_000), sample(600, 31, reset: 5_000),
                       sample(1200, 32, reset: 900_000)]
        XCTAssertEqual(engine.samplesSinceReset(samples).map(\.usedPercent), [32])
    }

    // resets_at jitters between fetches; only a real advance is a rollover.
    func testSubMinuteResetJitterIsNotARollover() {
        let samples = [sample(0, 30, reset: 5_000), sample(600, 31, reset: 5_000.4),
                       sample(1200, 32, reset: 4_999.6)]
        XCTAssertEqual(engine.samplesSinceReset(samples).count, 3)
    }

    // MARK: - Burn rate

    func testBurnRateNeedsTwoSamples() {
        XCTAssertNil(engine.burnRate(samples: [], now: Date(timeIntervalSince1970: 3_600),
                                     label: "5h"))
        XCTAssertNil(engine.burnRate(samples: [sample(0, 10)],
                                     now: Date(timeIntervalSince1970: 3_600), label: "5h"))
    }

    // A slope measured over a couple of minutes is noise, not a rate.
    func testBurnRateNeedsAFifteenMinuteSpan() {
        let short = [sample(0, 10), sample(14 * 60.0, 13)]
        XCTAssertNil(engine.burnRate(samples: short,
                                     now: Date(timeIntervalSince1970: 14 * 60.0), label: "5h"))
        let long = [sample(0, 10), sample(15 * 60.0, 13)]
        XCTAssertEqual(try XCTUnwrap(engine.burnRate(
            samples: long, now: Date(timeIntervalSince1970: 15 * 60.0), label: "5h")),
                       12, accuracy: 1e-9)
    }

    func testBurnRateIsNeverNegative() {
        let wobbling = [sample(0, 40), sample(3_600, 38)]
        XCTAssertEqual(engine.burnRate(samples: wobbling,
                                       now: Date(timeIntervalSince1970: 3_600),
                                       label: "5h"), 0)
    }

    func testBurnRateFallsBackToTheLastTwoSamplesOutsideTheLookback() {
        // Both samples are far older than the 90-minute "5h" lookback.
        let old = [sample(0, 10), sample(3_600, 20)]
        let now = Date(timeIntervalSince1970: 10 * 3_600.0)
        XCTAssertEqual(try XCTUnwrap(engine.burnRate(samples: old, now: now, label: "5h")),
                       10, accuracy: 1e-9)
    }

    // MARK: - Hysteresis

    func testClassificationIsStickyAtTheBoundary() {
        let engine = ForecastEngine()
        let margin: TimeInterval = 10 * 60.0      // inside the tight band either way

        XCTAssertEqual(engine.classify(margin: margin, previousState: nil), .tight)
        XCTAssertEqual(engine.classify(margin: margin, previousState: .unsafe), .unsafe)
        XCTAssertEqual(engine.classify(margin: margin, previousState: .safe), .safe)

        // Well beyond the band the previous state stops mattering.
        XCTAssertEqual(engine.classify(margin: 2 * 3_600.0, previousState: .unsafe), .tight)
        XCTAssertEqual(engine.classify(margin: -2 * 3_600.0, previousState: .safe), .tight)
        XCTAssertEqual(engine.classify(margin: 2 * 3_600.0, previousState: nil), .safe)
        XCTAssertEqual(engine.classify(margin: -2 * 3_600.0, previousState: nil), .unsafe)
    }

    func testAnUnknownMarginIsAlwaysGathering() {
        XCTAssertEqual(engine.classify(margin: nil, previousState: .unsafe), .gathering)
    }

    // MARK: - Windows without a reset time

    func testAWindowWithNoResetTimeIsNeverUnsafe() {
        let window = UsageWindow(label: "week", usedPercent: 80, resetsAt: nil,
                                 approximate: false)
        let samples = [sample(0, 10), sample(3_600, 80)]
        let forecast = engine.forecast(window: window, samples: samples,
                                       now: Date(timeIntervalSince1970: 3_600))
        XCTAssertEqual(forecast.state, .tight)
        XCTAssertNil(forecast.resetIn)
        XCTAssertNil(forecast.safeRate)
    }

    func testAnIdleWindowWithNoResetTimeIsSafe() {
        let window = UsageWindow(label: "week", usedPercent: 10, resetsAt: nil,
                                 approximate: false)
        let samples = [sample(0, 10), sample(3_600, 10)]
        let forecast = engine.forecast(window: window, samples: samples,
                                       now: Date(timeIntervalSince1970: 3_600))
        XCTAssertEqual(forecast.state, .safe)
    }

    func testLeadTimeIsNeverNegative() {
        // Empty *after* the reset: unsafe classification cannot produce a
        // negative "…before reset" figure.
        let window = UsageWindow(label: "5h", usedPercent: 50,
                                 resetsAt: Date(timeIntervalSince1970: 7_200),
                                 approximate: false)
        let samples = [sample(0, 49), sample(3_600, 50)]
        let forecast = engine.forecast(window: window, samples: samples,
                                       now: Date(timeIntervalSince1970: 3_600),
                                       previousState: .unsafe)
        if forecast.state == .unsafe {
            XCTAssertTrue(forecast.leadTime == nil || forecast.leadTime! > 0)
        }
    }
}
