import XCTest
@testable import LLMUsage

/// The Python implementation stays installed during migration, so its files are
/// strictly read-only to us: these tests assert the source bytes never change.
final class LegacyImporterTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("legacy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ contents: String, to name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func makeStore() throws -> HistoryStore {
        try HistoryStore(database: SQLiteDatabase(path: ":memory:"))
    }

    private var historyLines: String {
        """
        {"ts": 100.0, "provider": "Claude", "label": "5h", "used_pct": 10.0, "resets_at": 9000.0}
        {"ts": 400.0, "provider": "Claude", "label": "5h", "used_pct": 22.0, "resets_at": 9000.0}
        {"ts": 400.0, "provider": "Codex", "label": "week", "used_pct": 5.0, "resets_at": null}
        """
    }

    private var stateJSON: String {
        """
        {"periods": {
           "Claude:week": {"cur_end": 700000.0, "cur_peak": 31.0,
                           "done": [{"end": 100000.0, "peak": 88.0},
                                    {"end": 200000.0, "peak": 96.0}]},
           "Grok:week": {"cur_end": null, "cur_peak": 4.0, "done": []}
        }}
        """
    }

    // MARK: - Importing

    func testImportsEveryValidHistoryLine() async throws {
        let store = try makeStore()
        let history = try write(historyLines, to: "history.jsonl")
        let importer = LegacyImporter(store: store)

        let result = try await importer.importIfNeeded(historyURL: history, stateURL: nil)
        XCTAssertTrue(result.didImport)
        XCTAssertEqual(result.samplesImported, 3)

        let claude = try await store.samples(provider: .claude, label: "5h")
        XCTAssertEqual(claude.map(\.usedPercent), [10, 22])
        let codex = try await store.samples(provider: .codex)
        XCTAssertNil(codex.first?.resetsAt)
    }

    // One truncated line at the end of a log must not cost the user the rest of
    // their history.
    func testMalformedLinesAreSkippedWithoutAbortingTheImport() async throws {
        let store = try makeStore()
        let messy = """
        {"ts": 100.0, "provider": "Claude", "label": "5h", "used_pct": 10.0, "resets_at": 9000.0}
        not json at all
        {"ts": 200.0, "provider": "Nope", "label": "5h", "used_pct": 1.0, "resets_at": null}
        {"missing": "fields"}
        {"ts": 300.0, "provider": "Claude", "label": "5h", "used_
        {"ts": 400.0, "provider": "Claude", "label": "5h", "used_pct": 22.0, "resets_at": 9000.0}
        """
        let history = try write(messy, to: "history.jsonl")
        let result = try await LegacyImporter(store: store)
            .importIfNeeded(historyURL: history, stateURL: nil)
        XCTAssertEqual(result.samplesImported, 2)
        XCTAssertEqual(result.linesSkipped, 4)
    }

    func testImportsCompletedPeriodsFromState() async throws {
        let store = try makeStore()
        let state = try write(stateJSON, to: "state.json")
        let result = try await LegacyImporter(store: store)
            .importIfNeeded(historyURL: nil, stateURL: state)

        XCTAssertEqual(result.periodsImported, 2)
        let periods = try await store.completedPeriods(provider: .claude, label: "week")
        XCTAssertEqual(periods.map(\.peak), [88, 96])
        let grokPeriods = try await store.completedPeriods(provider: .grok,
                                                           label: "week")
        XCTAssertTrue(grokPeriods.isEmpty)
    }

    /// The in-flight period is not yet in `completed_periods`, so it would be
    /// lost unless it is carried over separately.
    func testCarriesOverTheInFlightPeriodTrackers() async throws {
        let store = try makeStore()
        let settings = SettingsStore(defaults: try XCTUnwrap(
            UserDefaults(suiteName: "legacy-\(UUID().uuidString)")))
        let state = try write(stateJSON, to: "state.json")

        _ = try await LegacyImporter(store: store, settings: settings)
            .importIfNeeded(historyURL: nil, stateURL: state)

        let trackers = settings.periodTrackers
        XCTAssertEqual(trackers["Claude:week"]?.currentPeak, 31)
        XCTAssertEqual(trackers["Claude:week"]?.currentEnd,
                       Date(timeIntervalSince1970: 700_000))
        XCTAssertEqual(trackers["Grok:week"]?.currentPeak, 4)
        XCTAssertNil(trackers["Grok:week"]?.currentEnd)
    }

    // MARK: - Idempotence

    func testImportRunsOnceAndIsMarkedComplete() async throws {
        let store = try makeStore()
        let history = try write(historyLines, to: "history.jsonl")
        let importer = LegacyImporter(store: store)

        let first = try await importer.importIfNeeded(historyURL: history, stateURL: nil)
        XCTAssertTrue(first.didImport)

        let second = try await importer.importIfNeeded(historyURL: history, stateURL: nil)
        XCTAssertFalse(second.didImport, "the migration marker should stop a re-run")
        XCTAssertEqual(second.samplesImported, 0)
        let samples = try await store.samples()
        XCTAssertEqual(samples.count, 3)
        let marker = try await store.metadata(LegacyImporter.migrationKey)
        XCTAssertEqual(marker, "1")
    }

    func testMissingSourceFilesAreNotAFailure() async throws {
        let store = try makeStore()
        let result = try await LegacyImporter(store: store).importIfNeeded(
            historyURL: directory.appendingPathComponent("nope.jsonl"),
            stateURL: directory.appendingPathComponent("nope.json"))
        XCTAssertEqual(result.samplesImported, 0)
        XCTAssertEqual(result.periodsImported, 0)
        // Still marked done: a fresh install has nothing to migrate and should
        // not re-scan on every launch.
        XCTAssertTrue(result.didImport)
    }

    // MARK: - The source must not be touched

    func testTheSourceFilesAreLeftByteForByteUnchanged() async throws {
        let store = try makeStore()
        let history = try write(historyLines, to: "history.jsonl")
        let state = try write(stateJSON, to: "state.json")
        let historyBefore = try Data(contentsOf: history)
        let stateBefore = try Data(contentsOf: state)

        _ = try await LegacyImporter(store: store).importIfNeeded(historyURL: history,
                                                                  stateURL: state)

        XCTAssertEqual(try Data(contentsOf: history), historyBefore)
        XCTAssertEqual(try Data(contentsOf: state), stateBefore)
        XCTAssertTrue(FileManager.default.fileExists(atPath: history.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: state.path))
    }

    func testAStateFileWithoutPeriodsIsHarmless() async throws {
        let store = try makeStore()
        let state = try write(#"{"coach": {}, "history_last_prune": 12.0}"#,
                              to: "state.json")
        let result = try await LegacyImporter(store: store)
            .importIfNeeded(historyURL: nil, stateURL: state)
        XCTAssertEqual(result.periodsImported, 0)
    }

    func testACorruptStateFileDoesNotLoseHistory() async throws {
        let store = try makeStore()
        let history = try write(historyLines, to: "history.jsonl")
        let state = try write("{ this is not json", to: "state.json")
        let result = try await LegacyImporter(store: store)
            .importIfNeeded(historyURL: history, stateURL: state)
        XCTAssertEqual(result.samplesImported, 3)
        XCTAssertEqual(result.periodsImported, 0)
    }
}
