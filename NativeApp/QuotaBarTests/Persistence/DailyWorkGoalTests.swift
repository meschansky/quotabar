import Combine
import XCTest
@testable import QuotaBar

/// The one new persisted value: today's AI-work goal.
final class DailyWorkGoalTests: XCTestCase {

    /// 2026-08-03 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_785_758_400)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func store() throws -> (SettingsStore, String, UserDefaults) {
        let suite = "DailyWorkGoalTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return (SettingsStore(defaults: defaults), suite, defaults)
    }

    func testAGoalSetTodayIsReadBackToday() throws {
        let (settings, suite, defaults) = try store()
        defer { defaults.removePersistentDomain(forName: suite) }

        settings.setDailyWorkGoal(4, now: now, calendar: calendar)
        let goal = settings.dailyWorkGoal(now: now, calendar: calendar)
        XCTAssertEqual(goal?.targetHours, 4)
        XCTAssertEqual(goal?.localDateKey, "2026-08-03")
    }

    /// The day rolls over on its own, without a write and without destroying
    /// what was stored.
    func testYesterdaysGoalIsIgnoredRatherThanApplied() throws {
        let (settings, suite, defaults) = try store()
        defer { defaults.removePersistentDomain(forName: suite) }

        settings.setDailyWorkGoal(4, now: now, calendar: calendar)
        let tomorrow = now.addingTimeInterval(86_400)
        XCTAssertNil(settings.dailyWorkGoal(now: tomorrow, calendar: calendar))
        XCTAssertEqual(settings.dailyWorkGoal(now: now, calendar: calendar)?
            .targetHours, 4, "yesterday's record is left intact")
    }

    func testTheGoalIsClampedToASensibleWorkingDay() throws {
        let (settings, suite, defaults) = try store()
        defer { defaults.removePersistentDomain(forName: suite) }

        settings.setDailyWorkGoal(0.1, now: now, calendar: calendar)
        XCTAssertEqual(settings.dailyWorkGoal(now: now, calendar: calendar)?
            .targetHours, 0.5)

        settings.setDailyWorkGoal(40, now: now, calendar: calendar)
        XCTAssertEqual(settings.dailyWorkGoal(now: now, calendar: calendar)?
            .targetHours, 16)
    }

    func testNoStoredGoalIsNilRatherThanZero() throws {
        let (settings, suite, defaults) = try store()
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(settings.dailyWorkGoal(now: now, calendar: calendar))
    }

    func testCorruptStoredDataIsIgnoredRatherThanCrashing() throws {
        let (settings, suite, defaults) = try store()
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(Data("not json".utf8), forKey: "dailyWorkGoal")
        XCTAssertNil(settings.dailyWorkGoal(now: now, calendar: calendar))
    }

    /// The Overview card must redraw the moment the goal moves.
    func testChangingTheGoalPublishesImmediately() throws {
        let (settings, suite, defaults) = try store()
        defer { defaults.removePersistentDomain(forName: suite) }

        let changed = expectation(description: "goal changed")
        let cancellable = settings.objectWillChange.sink { changed.fulfill() }
        settings.setDailyWorkGoal(3, now: now, calendar: calendar)
        wait(for: [changed], timeout: 0.5)
        withExtendedLifetime(cancellable) {}
    }

    func testTheGoalRoundTripsThroughItsCodableForm() throws {
        let goal = DailyWorkGoal(localDateKey: "2026-08-03", targetHours: 3.5)
        let data = try JSONEncoder.llmUsage.encode(goal)
        let decoded = try JSONDecoder.llmUsage.decode(DailyWorkGoal.self,
                                                      from: data)
        XCTAssertEqual(decoded, goal)
    }
}
