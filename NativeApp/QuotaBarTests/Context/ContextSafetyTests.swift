import XCTest
@testable import QuotaBar

/// The app's public promise is that other tools' files are opened read-only
/// and never modified, and that the support export leaks nothing. These are
/// the regression guards for both.
final class ContextSafetyTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = try ContextHomeFixture.make()
    }

    override func tearDown() {
        // Recursive: testScanningWorksWhenTheTreeIsNotWritable leaves nested
        // directories read-only too, and FileManager.removeItem needs write
        // permission all the way down or it fails silently (via `try?`) and
        // leaks the temp directory across runs.
        try? setPermissionsRecursively(0o755, at: home)
        ContextHomeFixture.remove(home)
    }

    /// Modification dates are the observable proof: a scan that wrote, created
    /// or touched anything would move one.
    func testScanningModifiesNothingOnDisk() throws {
        let before = try snapshot(of: home)
        // Guards against this test passing vacuously: snapshot(of:) used to
        // return an empty dictionary if the enumerator couldn't be built, and
        // XCTAssertEqual([:], [:]) below would then pass having compared
        // nothing to nothing. The fixture has well over a dozen files.
        XCTAssertGreaterThan(before.count, 10,
                             "fixture tree looks empty; this test would pass vacuously")
        _ = ContextEngine().ledger(home: home, project: nil, measured: nil)
        let after = try snapshot(of: home)
        XCTAssertEqual(before, after)
    }

    /// A read-only tree must still scan, rather than erroring or writing. Every
    /// directory in the fixture is made read-only, not just the root — a scan
    /// that only respects the top-level permission and writes inside a nested
    /// skill or plugin directory must still be caught.
    func testScanningWorksWhenTheTreeIsNotWritable() throws {
        try setPermissionsRecursively(0o555, at: home)
        let ledger = ContextEngine().ledger(home: home, project: nil, measured: nil)
        XCTAssertFalse(ledger.items.isEmpty)
    }

    /// The exporter is inclusion-based, so this is a guard rather than a new
    /// mechanism — but nothing from the ledger may ever reach a support file.
    func testDiagnosticsExportContainsNoLedgerContent() throws {
        let ledger = ContextEngine().ledger(home: home, project: nil, measured: nil)
        let suite = UserDefaults(suiteName: "quotabar.export.\(UUID().uuidString)")!
        let exporter = DiagnosticsExporter()
        let report = exporter.makeReport(snapshots: [],
                                         settings: SettingsStore(defaults: suite),
                                         historySampleCount: 0,
                                         now: Date())
        let text = String(decoding: try exporter.json(for: report), as: UTF8.self)

        for item in ledger.items {
            XCTAssertFalse(text.contains(item.path.path),
                           "export leaked a path: \(item.path.path)")
            // Short names ("beta", "demo", ...) risk colliding with unrelated
            // substrings elsewhere in the report (a version number, a status
            // word) and would make this a flaky false positive rather than a
            // real leak — so only names long enough to be distinctive are checked.
            if item.name.count > 4 {
                XCTAssertFalse(text.contains(item.name),
                               "export leaked an item name: \(item.name)")
            }
        }
    }

    private func snapshot(of root: URL) throws -> [String: Date] {
        var result: [String: Date] = [:]
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        // XCTUnwrap rather than a nil-coalescing guard: a construction
        // failure here must fail loudly, not silently degrade to an empty
        // snapshot that would make the caller's comparison pass vacuously.
        let walker = try XCTUnwrap(FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys))
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: Set(keys))
            result[url.path] = values.contentModificationDate
        }
        return result
    }

    private func setPermissionsRecursively(_ permissions: Int, at root: URL) throws {
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: root.path)
        guard let walker = manager.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for case let url as URL in walker
        where (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
    }
}
