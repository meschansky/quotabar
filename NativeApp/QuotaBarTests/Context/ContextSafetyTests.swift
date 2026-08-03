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
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: home.path)
        ContextHomeFixture.remove(home)
    }

    /// Modification dates are the observable proof: a scan that wrote, created
    /// or touched anything would move one.
    func testScanningModifiesNothingOnDisk() throws {
        let before = try snapshot(of: home)
        _ = ContextEngine().ledger(home: home, project: nil, measured: nil)
        let after = try snapshot(of: home)
        XCTAssertEqual(before, after)
    }

    /// A read-only tree must still scan, rather than erroring or writing.
    func testScanningWorksWhenTheTreeIsNotWritable() throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: home.path)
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
            if item.name.count > 4 {
                XCTAssertFalse(text.contains(item.name),
                               "export leaked an item name: \(item.name)")
            }
        }
    }

    private func snapshot(of root: URL) throws -> [String: Date] {
        var result: [String: Date] = [:]
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys) else { return result }
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: Set(keys))
            result[url.path] = values.contentModificationDate
        }
        return result
    }
}
