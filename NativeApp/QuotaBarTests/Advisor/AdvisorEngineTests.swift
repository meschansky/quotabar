import XCTest
@testable import QuotaBar

final class AdvisorEngineTests: XCTestCase {

    private let engine = AdvisorEngine()

    // MARK: - Constants

    func testConstantsMatchTheReference() {
        XCTAssertEqual(AdvisorEngine.activeRate, 0.5)
        XCTAssertEqual(AdvisorEngine.minimumIntervals, 8)
        XCTAssertEqual(AdvisorEngine.sessionGap, 30 * 60.0)
        XCTAssertEqual(AdvisorEngine.maximumInterval, 30 * 60.0)
        XCTAssertEqual(AdvisorEngine.minimumSessions, 5)
    }

    // MARK: - Golden parity

    func testTypicalRateMatchesTheReference() throws {
        for testCase in try loadAdvisorCases().typicalRate {
            assertClose(engine.typicalRate(samples: testCase.samples),
                        testCase.expected, testCase.name)
        }
    }

    func testSessionDurationsMatchTheReference() throws {
        for testCase in try loadAdvisorCases().sessions {
            let got = engine.sessions(testCase.samples)
            XCTAssertEqual(got.count, testCase.expected.count, testCase.name)
            for (got, want) in zip(got, testCase.expected) {
                XCTAssertEqual(got, want, accuracy: 1e-6, testCase.name)
            }
        }
    }

    func testTaskSizesMatchTheReference() throws {
        for testCase in try loadAdvisorCases().taskSizes {
            let got = engine.taskSizes(sampleGroups: testCase.sampleGroups)
            guard let want = testCase.expected else {
                XCTAssertNil(got, testCase.name)
                continue
            }
            for size in TaskSize.allCases {
                assertClose(got?[size], want[size], "\(testCase.name): \(size.rawValue)")
            }
        }
    }

    func testCapacityMatchesTheReference() throws {
        for testCase in try loadAdvisorCases().capacity {
            assertClose(engine.capacity(window: testCase.window, rate: testCase.rate),
                        testCase.expected, testCase.name)
        }
    }

    func testWindowReadinessMatchesTheReference() throws {
        for testCase in try loadAdvisorCases().windowReady {
            XCTAssertEqual(engine.windowReady(window: testCase.window,
                                              rate: testCase.rate,
                                              now: testCase.now,
                                              taskHours: testCase.taskHours),
                           testCase.expected, testCase.name)
        }
    }

    func testRankingMatchesTheReference() throws {
        for testCase in try loadAdvisorCases().ranking {
            let capacities = testCase.capacities.mapValues {
                ProviderCapacity(capacityHours: $0.capacity,
                                 approximate: $0.approx, estimated: $0.estimated)
            }
            let got = engine.rank(capacities)
            XCTAssertEqual(got.map(\.provider), testCase.expected.map(\.provider),
                           testCase.name)
            for (got, want) in zip(got, testCase.expected) {
                XCTAssertEqual(got.capacityHours, want.capacityHours, accuracy: 1e-6)
                XCTAssertEqual(got.approximate, want.approximate)
                XCTAssertEqual(got.estimated, want.estimated)
            }
        }
    }

    // The rate that stands in for a provider this user has never been measured
    // on: the median of every window that *has* been measured.
    func testOverallRateIsTheMedianOfEveryMeasuredWindow() {
        let rates: [ProviderID: [String: Double?]] = [
            .claude: ["5h": 7, "week": 2],
            .codex: ["5h": 4, "week": nil],
            .gemini: ["~day": nil],
        ]
        XCTAssertEqual(engine.overallRate(rates), 4)
        XCTAssertNil(engine.overallRate([.gemini: ["~day": nil]]))
        XCTAssertNil(engine.overallRate([:]))
    }

    // MARK: - Behaviour the fixtures pin down but are worth stating directly

    func testAProviderWithNoKnowableCapacityIsExcludedFromRanking() {
        let ranked = engine.rank([
            .claude: ProviderCapacity(capacityHours: nil, approximate: false,
                                      estimated: false),
            .codex: ProviderCapacity(capacityHours: 3, approximate: false,
                                     estimated: false),
        ])
        XCTAssertEqual(ranked.map(\.provider), [.codex])
    }

    // Swift dictionaries have no order, so equal capacities must still rank
    // deterministically or the recommendation would flip between refreshes.
    func testEqualCapacitiesRankInDisplayOrder() {
        let equal = ProviderCapacity(capacityHours: 4, approximate: false,
                                     estimated: false)
        let ranked = engine.rank([.gemini: equal, .claude: equal,
                                  .grok: equal, .codex: equal, .opendesign: equal])
        XCTAssertEqual(ranked.map(\.provider), ProviderCatalog.usageSupportedIDs)
    }

    func testTheTightestWindowDecidesProviderCapacity() {
        let windows = [
            UsageWindow(label: "5h", usedPercent: 10, resetsAt: nil, approximate: false),
            UsageWindow(label: "week", usedPercent: 94, resetsAt: nil, approximate: false),
        ]
        let capacity = engine.providerCapacity(windows: windows,
                                               rates: ["5h": 6, "week": 2])
        XCTAssertEqual(try XCTUnwrap(capacity), 3, accuracy: 1e-9)  // week: 6 / 2
    }

    func testEveryWindowMustAllowATaskForTheProviderToBeReady() {
        let now = Date(timeIntervalSince1970: 0)
        let windows = [
            UsageWindow(label: "5h", usedPercent: 10,
                        resetsAt: Date(timeIntervalSince1970: 3_600), approximate: false),
            UsageWindow(label: "week", usedPercent: 94,
                        resetsAt: Date(timeIntervalSince1970: 4 * 86_400.0),
                        approximate: false),
        ]
        let readiness = engine.readiness(windows: windows, rates: ["5h": 6, "week": 2],
                                         now: now, taskSizes: [.quickFix: 1, .longRun: 5])
        XCTAssertEqual(readiness[.quickFix], .ready)
        XCTAssertEqual(readiness[.longRun], .notReady)
    }

    func testAnUnmeasuredWindowMakesReadinessUnknown() {
        let now = Date(timeIntervalSince1970: 0)
        let windows = [
            UsageWindow(label: "5h", usedPercent: 10, resetsAt: nil, approximate: false),
            UsageWindow(label: "week", usedPercent: 10, resetsAt: nil, approximate: false),
        ]
        let readiness = engine.readiness(windows: windows,
                                         rates: ["5h": 6, "week": nil],
                                         now: now, taskSizes: [.quickFix: 1])
        XCTAssertEqual(readiness[.quickFix], .unknown)
    }

    func testReadinessIsEmptyWhileTaskSizesAreStillBeingLearned() {
        let windows = [UsageWindow(label: "5h", usedPercent: 10, resetsAt: nil,
                                   approximate: false)]
        XCTAssertTrue(engine.readiness(windows: windows, rates: ["5h": 6],
                                       now: Date(timeIntervalSince1970: 0),
                                       taskSizes: nil).isEmpty)
    }

    // MARK: - End to end

    func testSummaryMatchesTheReferenceImplementation() throws {
        let testCase = try XCTUnwrap(try loadAdvisorCases().buildAdvisor.first)
        let forecastEngine = ForecastEngine()

        var forecasts: [ProviderID: [UsageForecast]] = [:]
        for snapshot in testCase.providers where snapshot.hasUsableUsage {
            forecasts[snapshot.provider] = snapshot.windows.map { window in
                forecastEngine.forecast(
                    window: window,
                    samples: testCase.history.filter {
                        $0.provider == snapshot.provider && $0.label == window.label
                    },
                    now: testCase.now
                )
            }
        }

        let summary = engine.summarize(snapshots: testCase.providers,
                                       forecasts: forecasts,
                                       history: testCase.history,
                                       periods: testCase.periods,
                                       plans: testCase.plans,
                                       now: testCase.now)
        let want = testCase.expected

        XCTAssertEqual(summary.ranked.map(\.provider), want.ranked.map(\.provider),
                       "recommendation order")
        for (got, expected) in zip(summary.ranked, want.ranked) {
            XCTAssertEqual(got.capacityHours, expected.capacityHours, accuracy: 1e-6,
                           got.provider.displayName)
            XCTAssertEqual(got.approximate, expected.approximate, got.provider.displayName)
            XCTAssertEqual(got.estimated, expected.estimated, got.provider.displayName)
        }

        for size in TaskSize.allCases {
            assertClose(summary.taskSizes?[size], want.sizes?[size], size.rawValue)
        }

        XCTAssertEqual(Set(summary.readiness.keys), Set(want.readiness.keys))
        for (provider, expected) in want.readiness {
            for (size, verdict) in expected {
                XCTAssertEqual(summary.readiness[provider]?[size], verdict,
                               "\(provider.displayName) \(size.rawValue)")
            }
        }

        XCTAssertEqual(Set(summary.rates.keys), Set(want.rates.keys))
        for (provider, labels) in want.rates {
            // An unmeasured window must be recorded as nil, not dropped: the
            // difference decides whether the provider is flagged as estimated.
            XCTAssertEqual(Set(summary.rates[provider]?.keys ?? [:].keys),
                           Set(labels.keys), provider.displayName)
            for (label, rate) in labels {
                assertClose(summary.rates[provider]?.rate(for: label), rate,
                            "\(provider.displayName) \(label)")
            }
        }

        XCTAssertEqual(summary.subscriptions, want.subscriptions)

        // The reference renders pace as a sentence; the engine produces the
        // value behind it. Task 7 asserts the wording.
        for (provider, text) in want.pace {
            switch summary.pace[provider] {
            case .overSafePace(let percent):
                XCTAssertEqual(text, "\(percent)% over safe pace", provider.displayName)
            case .atSafePace:
                XCTAssertEqual(text, "at safe pace", provider.displayName)
            case .wellWithinPace:
                XCTAssertEqual(text, "well within pace", provider.displayName)
            case nil:
                XCTAssertEqual(text, "", provider.displayName)
            }
        }
    }

    func testAnUnmeasuredProviderStillRanksOnTheUsersGeneralRate() throws {
        let testCase = try XCTUnwrap(try loadAdvisorCases().buildAdvisor.first)
        let summary = engine.summarize(snapshots: testCase.providers, forecasts: [:],
                                       history: testCase.history,
                                       periods: testCase.periods, plans: testCase.plans,
                                       now: testCase.now)
        // Gemini has no measured rate of its own but must still be a candidate,
        // flagged as an estimate rather than dropped.
        let gemini = try XCTUnwrap(summary.ranked.first { $0.provider == .gemini })
        XCTAssertTrue(gemini.estimated)
        XCTAssertTrue(gemini.approximate)
    }

    func testProvidersWithoutUsableUsageAreIgnored() throws {
        let testCase = try XCTUnwrap(try loadAdvisorCases().buildAdvisor.first)
        let summary = engine.summarize(snapshots: testCase.providers, forecasts: [:],
                                       history: testCase.history,
                                       periods: testCase.periods, plans: testCase.plans,
                                       now: testCase.now)
        XCTAssertFalse(summary.ranked.contains { $0.provider == .grok })
    }
}
