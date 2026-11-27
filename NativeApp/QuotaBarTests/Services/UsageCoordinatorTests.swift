import XCTest
@testable import QuotaBar

/// A provider whose behaviour the test dictates. No network, no Keychain.
private struct FakeProvider: UsageProvider {
    let id: ProviderID
    let behaviour: @Sendable (Date) async throws -> UsageSnapshot

    func detect() async -> ConnectionState { .connected }

    func fetchUsage(now: Date) async throws -> UsageSnapshot {
        try await behaviour(now)
    }

    static func healthy(_ id: ProviderID, percent: Double = 20,
                        delay: Duration = .zero) -> FakeProvider {
        FakeProvider(id: id) { now in
            if delay != .zero { try await Task.sleep(for: delay) }
            return UsageSnapshot(
                provider: id,
                windows: [UsageWindow(label: "5h", usedPercent: percent,
                                      resetsAt: now.addingTimeInterval(3_600),
                                      approximate: false)],
                status: .ok, fetchedAt: now)
        }
    }

    static func failing(_ id: ProviderID, error: Error) -> FakeProvider {
        FakeProvider(id: id) { _ in throw error }
    }
}

@MainActor
final class UsageCoordinatorTests: XCTestCase {

    private var settings: SettingsStore!
    private var suiteName: String!

    override func setUp() async throws {
        suiteName = "coordinator-\(UUID().uuidString)"
        settings = SettingsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
    }

    override func tearDown() async throws {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    private func makeCoordinator(
        providers: [any UsageProvider],
        now: Date = Date(timeIntervalSince1970: 1_785_715_200),
        timeout: TimeInterval = 8,
        enabledProviders: Set<ProviderID>? = nil
    ) throws -> (UsageCoordinator, HistoryStore) {
        let store = try HistoryStore(database: SQLiteDatabase(path: ":memory:"))
        let clock = ClockStub(now)
        settings.replaceProviderSelection(
            enabled: enabledProviders
                ?? Set(providers.map(\.id).filter(ProviderCatalog.isUsageSupported)),
            primary: nil)
        let coordinator = UsageCoordinator(providers: providers, history: store,
                                           settings: settings,
                                           providerTimeout: timeout,
                                           now: { clock.value })
        return (coordinator, store)
    }

    /// A settable clock so "stale 12m" can be asserted without waiting.
    private final class ClockStub: @unchecked Sendable {
        var value: Date
        init(_ value: Date) { self.value = value }
    }

    // MARK: - Concurrency

    func testAllProvidersRefreshConcurrently() async throws {
        let providers: [any UsageProvider] = ProviderCatalog.usageSupportedIDs.map {
            FakeProvider.healthy($0, delay: .milliseconds(300))
        }
        let (coordinator, _) = try makeCoordinator(providers: providers)

        let started = ContinuousClock.now
        await coordinator.refresh()
        let elapsed = ContinuousClock.now - started

        XCTAssertEqual(coordinator.snapshots.count, providers.count)
        // The 300 ms fetches run in parallel.
        XCTAssertLessThan(elapsed, .milliseconds(900))
    }

    func testASecondRefreshJoinsTheFirstRatherThanOverlapping() async throws {
        let counter = CallCounter()
        let provider = FakeProvider(id: .claude) { now in
            await counter.increment()
            try await Task.sleep(for: .milliseconds(200))
            return UsageSnapshot(provider: .claude, windows: [], status: .ok,
                                 fetchedAt: now)
        }
        let (coordinator, _) = try makeCoordinator(providers: [provider])

        async let first: Void = coordinator.refresh()
        async let second: Void = coordinator.refresh()
        _ = await (first, second)

        let calls = await counter.count
        XCTAssertEqual(calls, 1, "the second refresh should join the first")
        XCTAssertFalse(coordinator.isRefreshing)
    }

    private actor CallCounter {
        private(set) var count = 0
        func increment() { count += 1 }
    }

    func testRefreshOnlyCallsEnabledProviders() async throws {
        let claudeCalls = CallCounter()
        let codexCalls = CallCounter()
        let claude = FakeProvider(id: .claude) { now in
            await claudeCalls.increment()
            return try await FakeProvider.healthy(.claude).fetchUsage(now: now)
        }
        let codex = FakeProvider(id: .codex) { now in
            await codexCalls.increment()
            return try await FakeProvider.healthy(.codex).fetchUsage(now: now)
        }
        let (coordinator, _) = try makeCoordinator(
            providers: [claude, codex], enabledProviders: [.claude])

        await coordinator.refresh()

        let claudeCount = await claudeCalls.count
        let codexCount = await codexCalls.count
        XCTAssertEqual(claudeCount, 1)
        XCTAssertEqual(codexCount, 0)
        XCTAssertEqual(coordinator.snapshots.map(\.provider), [.claude])
        XCTAssertFalse(coordinator.advisor.ranked.contains { $0.provider == .codex })
    }

    func testDisablingAProviderRemovesItsCurrentSnapshotOnNextRefresh() async throws {
        let providers: [any UsageProvider] = [
            FakeProvider.healthy(.claude), FakeProvider.healthy(.codex),
        ]
        let (coordinator, store) = try makeCoordinator(providers: providers)
        await coordinator.refresh()
        XCTAssertEqual(coordinator.snapshots.map(\.provider), [.claude, .codex])
        let samplesBeforeDisable = try await store.samples(provider: .codex)
        XCTAssertEqual(samplesBeforeDisable.count, 1)

        settings.setProviderEnabled(.codex, enabled: false)
        await coordinator.refresh()

        XCTAssertEqual(coordinator.snapshots.map(\.provider), [.claude])
        XCTAssertNil(coordinator.snapshot(for: .codex))
        let samplesAfterDisable = try await store.samples(provider: .codex)
        XCTAssertEqual(samplesAfterDisable.count, 1,
                       "disabling must preserve retained history")
    }

    // MARK: - Isolation

    func testOneFailureDoesNotSuppressTheOthers() async throws {
        let providers: [any UsageProvider] = [
            FakeProvider.healthy(.claude, percent: 10),
            FakeProvider.failing(.codex, error: ProviderError.unavailable("boom")),
            FakeProvider.healthy(.grok, percent: 30),
            FakeProvider.healthy(.gemini, percent: 40),
        ]
        let (coordinator, _) = try makeCoordinator(providers: providers)
        await coordinator.refresh()

        XCTAssertEqual(coordinator.snapshots.count, 4)
        let healthy = coordinator.snapshots.filter { $0.status == .ok }
        XCTAssertEqual(healthy.count, 3)
        XCTAssertEqual(coordinator.snapshot(for: .codex)?.status, .error)
    }

    func testProvidersAppearInDisplayOrderRegardlessOfCompletionOrder() async throws {
        let providers: [any UsageProvider] = [
            FakeProvider.healthy(.gemini, delay: .milliseconds(10)),
            FakeProvider.healthy(.grok, delay: .milliseconds(120)),
            FakeProvider.healthy(.claude, delay: .milliseconds(60)),
            FakeProvider.healthy(.codex),
            FakeProvider.healthy(.opendesign, delay: .milliseconds(20)),
        ]
        let (coordinator, _) = try makeCoordinator(providers: providers)
        await coordinator.refresh()
        XCTAssertEqual(coordinator.snapshots.map(\.provider),
                       ProviderCatalog.usageSupportedIDs)
    }

    // MARK: - Stale fallback

    func testAFailureAfterASuccessBecomesStaleWithAnAge() async throws {
        let shouldFail = Flag()
        let provider = FakeProvider(id: .claude) { now in
            if await shouldFail.value { throw ProviderError.unavailable("offline") }
            return UsageSnapshot(
                provider: .claude,
                windows: [UsageWindow(label: "5h", usedPercent: 55, resetsAt: nil,
                                      approximate: false)],
                status: .ok, fetchedAt: now)
        }
        let base = Date(timeIntervalSince1970: 1_785_715_200)
        let store = try HistoryStore(database: SQLiteDatabase(path: ":memory:"))
        let clock = ClockStub(base)
        settings.replaceProviderSelection(enabled: [.claude], primary: .claude)
        let coordinator = UsageCoordinator(providers: [provider], history: store,
                                           settings: settings, providerTimeout: 8,
                                           now: { clock.value })

        await coordinator.refresh()
        XCTAssertEqual(coordinator.snapshot(for: .claude)?.status, .ok)

        await shouldFail.set(true)
        clock.value = base.addingTimeInterval(12 * 60.0)
        await coordinator.refresh()

        let stale = try XCTUnwrap(coordinator.snapshot(for: .claude))
        XCTAssertEqual(stale.status, .stale)
        XCTAssertEqual(stale.windows.first?.usedPercent, 55, "last good data is kept")
        XCTAssertEqual(stale.fetchedAt, base, "the age is measured from the good fetch")
        XCTAssertTrue(stale.detail.contains("12m"), "got \(stale.detail)")
    }

    func testAFailureWithNoCachedDataBecomesAnError() async throws {
        let (coordinator, _) = try makeCoordinator(providers: [
            FakeProvider.failing(.grok, error: ProviderError.unavailable("no log")),
        ])
        await coordinator.refresh()
        let snapshot = try XCTUnwrap(coordinator.snapshot(for: .grok))
        XCTAssertEqual(snapshot.status, .error)
        XCTAssertTrue(snapshot.windows.isEmpty)
    }

    func testAMissingCLIReadsAsNotConnectedRatherThanAnError() async throws {
        let (coordinator, _) = try makeCoordinator(providers: [
            FakeProvider.failing(.codex, error: ProviderError.notInstalled("codex CLI not found")),
        ])
        await coordinator.refresh()
        XCTAssertEqual(coordinator.snapshot(for: .codex)?.status, .notConnected)
    }

    private actor Flag {
        private(set) var value = false
        func set(_ newValue: Bool) { value = newValue }
    }

    // MARK: - Timeout

    func testProviderTimeoutIsEightSeconds() {
        XCTAssertEqual(UsageCoordinator.defaultProviderTimeout, 8)
    }

    func testAHangingProviderTimesOutWithoutBlockingTheRest() async throws {
        let hanging = FakeProvider(id: .claude) { _ in
            try await Task.sleep(for: .seconds(30))
            throw ProviderError.unavailable("never reached")
        }
        let (coordinator, _) = try makeCoordinator(
            providers: [hanging, FakeProvider.healthy(.codex, percent: 5)],
            timeout: 0.2)

        let started = ContinuousClock.now
        await coordinator.refresh()
        let elapsed = ContinuousClock.now - started

        XCTAssertLessThan(elapsed, .seconds(3), "the hang must not hold up the refresh")
        XCTAssertEqual(coordinator.snapshot(for: .claude)?.status, .error)
        XCTAssertEqual(coordinator.snapshot(for: .codex)?.status, .ok)
    }

    // MARK: - History

    func testARefreshRecordsEachWindowExactlyOnce() async throws {
        let (coordinator, store) = try makeCoordinator(providers: [
            FakeProvider.healthy(.claude, percent: 10),
            FakeProvider.healthy(.codex, percent: 20),
        ])
        await coordinator.refresh()
        let afterOne = try await store.samples()
        XCTAssertEqual(afterOne.count, 2)

        // Refreshing again at the same instant must not duplicate the reading.
        await coordinator.refresh()
        let afterTwo = try await store.samples()
        XCTAssertEqual(afterTwo.count, 2)
    }

    func testFailedProvidersContributeNoHistory() async throws {
        let (coordinator, store) = try makeCoordinator(providers: [
            FakeProvider.failing(.grok, error: ProviderError.unavailable("no log")),
        ])
        await coordinator.refresh()
        let samples = try await store.samples()
        XCTAssertTrue(samples.isEmpty)
    }

    // MARK: - Secrets

    /// Nothing a provider throws may reach the UI, the log or diagnostics with
    /// credential material in it.
    func testErrorMessagesNeverCarryCredentials() async throws {
        struct LeakyError: Error {
            var localizedDescription: String {
                "Authorization: Bearer sk-ant-oat01-FIXTURE-SECRET-MARKER refreshToken=abc"
            }
        }
        let providers: [any UsageProvider] = [
            FakeProvider.failing(.claude, error: LeakyError()),
            FakeProvider.failing(.codex, error: NSError(
                domain: "accessToken=sk-ant-FIXTURE-SECRET-MARKER", code: 42)),
        ]
        let (coordinator, _) = try makeCoordinator(providers: providers)
        await coordinator.refresh()

        let forbidden = ["accessToken", "refreshToken", "Authorization",
                         "FIXTURE-SECRET-MARKER", "Bearer", "sk-ant"]
        for snapshot in coordinator.snapshots {
            for term in forbidden {
                XCTAssertFalse(snapshot.detail.localizedCaseInsensitiveContains(term),
                               "\(snapshot.provider.displayName) leaked \"\(term)\": "
                               + snapshot.detail)
            }
        }
    }

    // MARK: - Derived state

    func testRefreshPublishesForecastsAndAdvisor() async throws {
        let (coordinator, _) = try makeCoordinator(providers: [
            FakeProvider.healthy(.claude, percent: 30),
        ])
        await coordinator.refresh()
        XCTAssertNotNil(coordinator.lastRefresh)
        XCTAssertFalse(coordinator.isRefreshing)
        // One reading is not yet a rate, so the forecast exists but is learning.
        XCTAssertEqual(coordinator.forecasts[.claude]?.first?.state, .gathering)
    }

    func testCompletedPeriodsAreRolledIntoDurableStorage() async throws {
        let base = Date(timeIntervalSince1970: 1_785_715_200)
        let clock = ClockStub(base)
        let store = try HistoryStore(database: SQLiteDatabase(path: ":memory:"))
        let resets = Isolated(base.addingTimeInterval(3_600))
        let provider = FakeProvider(id: .claude) { now in
            UsageSnapshot(
                provider: .claude,
                windows: [UsageWindow(label: "week", usedPercent: 42,
                                      resetsAt: await resets.value, approximate: false)],
                status: .ok, fetchedAt: now)
        }
        settings.replaceProviderSelection(enabled: [.claude], primary: .claude)
        let coordinator = UsageCoordinator(providers: [provider], history: store,
                                           settings: settings, providerTimeout: 8,
                                           now: { clock.value })
        await coordinator.refresh()

        // The window rolls over to a new period.
        await resets.set(base.addingTimeInterval(8 * 86_400.0))
        clock.value = base.addingTimeInterval(3_700)
        await coordinator.refresh()

        let periods = try await store.completedPeriods(provider: .claude, label: "week")
        XCTAssertEqual(periods.count, 1)
        XCTAssertEqual(periods.first?.peak, 42)
    }

    private actor Isolated<T: Sendable> {
        private(set) var value: T
        init(_ value: T) { self.value = value }
        func set(_ newValue: T) { value = newValue }
    }
}
