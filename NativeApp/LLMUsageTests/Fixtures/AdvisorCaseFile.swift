import Foundation
import XCTest
@testable import LLMUsage

extension XCTestCase {
    /// The golden cases computed by the Python reference implementation.
    func loadAdvisorCases(file: StaticString = #filePath,
                          line: UInt = #line) throws -> AdvisorCaseFile {
        let bundle = Bundle(for: type(of: self))
        let url = try XCTUnwrap(
            bundle.url(forResource: "advisor-cases", withExtension: "json"),
            "advisor-cases.json is not in the test bundle", file: file, line: line
        )
        return try JSONDecoder.llmUsage.decode(AdvisorCaseFile.self,
                                               from: Data(contentsOf: url))
    }

    /// Compares optional doubles, where nil means "not knowable" and must not
    /// silently compare equal to zero.
    func assertClose(_ actual: Double?, _ expected: Double?, accuracy: Double = 1e-6,
                     _ message: @autoclosure () -> String = "",
                     file: StaticString = #filePath, line: UInt = #line) {
        switch (actual, expected) {
        case (nil, nil):
            break
        case let (actual?, expected?):
            XCTAssertEqual(actual, expected, accuracy: accuracy, message(),
                           file: file, line: line)
        default:
            XCTFail("\(message()): expected \(String(describing: expected)), "
                    + "got \(String(describing: actual))", file: file, line: line)
        }
    }
}

/// Decodes `advisor-cases.json`, whose golden values are computed by the Python
/// reference implementation (see `generate_fixtures.py`). The Swift engines are
/// compared against these, so this type is the parity contract.
struct AdvisorCaseFile: Decodable {
    let now: Date
    let percentile: [PercentileCase]
    let forecast: [ForecastCase]
    let typicalRate: [TypicalRateCase]
    let sessions: [SessionCase]
    let taskSizes: [TaskSizeCase]
    let capacity: [CapacityCase]
    let windowReady: [WindowReadyCase]
    let ranking: [RankingCase]
    let periods: [PeriodCase]
    let verdict: [VerdictCase]
    let subscriptions: [SubscriptionCase]
    let buildAdvisor: [BuildAdvisorCase]

    enum CodingKeys: String, CodingKey {
        case now, percentile, forecast, sessions, capacity, ranking, periods
        case verdict, subscriptions
        case typicalRate = "typical_rate"
        case taskSizes = "task_sizes"
        case windowReady = "window_ready"
        case buildAdvisor = "build_advisor"
    }

    struct PercentileCase: Decodable {
        let name: String
        let values: [Double]
        let p: Double
        let expected: Double?
    }

    struct ForecastCase: Decodable {
        let name: String
        let window: UsageWindow
        let samples: [ActivitySample]
        let now: Date
        let previousState: ForecastState?
        let expected: UsageForecast

        enum CodingKeys: String, CodingKey {
            case name, window, samples, now, expected
            case previousState = "previous_state"
        }
    }

    struct TypicalRateCase: Decodable {
        let name: String
        let samples: [ActivitySample]
        let expected: Double?
    }

    struct SessionCase: Decodable {
        let name: String
        let samples: [ActivitySample]
        /// Session durations in hours.
        let expected: [Double]
    }

    struct TaskSizeCase: Decodable {
        let name: String
        let sampleGroups: [[ActivitySample]]
        let expected: [TaskSize: Double]?

        enum CodingKeys: String, CodingKey {
            case name, expected
            case sampleGroups = "sample_groups"
        }
    }

    struct CapacityCase: Decodable {
        let name: String
        let window: UsageWindow
        let rate: Double?
        let expected: Double?
    }

    struct WindowReadyCase: Decodable {
        let name: String
        let window: UsageWindow
        let rate: Double?
        let now: Date
        let taskHours: Double
        let expected: Readiness

        enum CodingKeys: String, CodingKey {
            case name, window, rate, now, expected
            case taskHours = "task_hours"
        }
    }

    /// The `{capacity, approx, estimated}` input to ranking; capacity may be
    /// nil, which is what excludes a provider from the ranking entirely.
    struct CapacityInput: Decodable {
        let capacity: Double?
        let approx: Bool
        let estimated: Bool
    }

    struct RankingCase: Decodable {
        let name: String
        let capacities: [ProviderID: CapacityInput]
        let expected: [RankedProvider]
    }

    struct PeriodUpdate: Decodable {
        let provider: ProviderID
        let window: UsageWindow
    }

    struct PeriodCase: Decodable {
        let name: String
        let updates: [PeriodUpdate]
        /// Keyed "Provider:label", as the Python cache stores it.
        let expected: [String: PeriodTracker]
    }

    struct VerdictCase: Decodable {
        let name: String
        let peaks: [Double]
        let expected: SubscriptionVerdict
    }

    struct SubscriptionCase: Decodable {
        let name: String
        let periods: [String: PeriodTracker]
        let plans: [ProviderID: SubscriptionPlan]
        let expected: [SubscriptionRow]
    }

    struct BuildAdvisorCase: Decodable {
        let name: String
        let providers: [UsageSnapshot]
        let history: [ActivitySample]
        let now: Date
        let periods: [String: PeriodTracker]
        let plans: [ProviderID: SubscriptionPlan]
        let expected: ExpectedAdvisor
    }

    /// The reference implementation's whole advisor output, including the
    /// sentences it renders — those are asserted by the presentation layer, not
    /// by the engines.
    struct ExpectedAdvisor: Decodable {
        let rates: [ProviderID: [String: Double?]]
        let sizes: [TaskSize: Double]?
        let ranked: [RankedProvider]
        let readiness: [ProviderID: [TaskSize: Readiness]]
        let recommend: String?
        let readinessLine: String?
        let pace: [ProviderID: String]
        let subscriptions: [SubscriptionRow]

        enum CodingKeys: String, CodingKey {
            case rates, sizes, ranked, readiness, recommend, pace, subscriptions
            case readinessLine = "readiness_line"
        }
    }
}
