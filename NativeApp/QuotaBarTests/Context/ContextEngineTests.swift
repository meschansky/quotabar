import XCTest
@testable import QuotaBar

final class ContextEngineTests: XCTestCase {

    private var home: URL!
    private let engine = ContextEngine()

    override func setUpWithError() throws {
        home = try ContextHomeFixture.make()
    }

    override func tearDown() {
        ContextHomeFixture.remove(home)
    }

    func testMergesEveryCLIIntoOneLedger() {
        let ledger = engine.ledger(home: home, project: nil, measured: nil)
        XCTAssertEqual(Set(ledger.items.map(\.cli)),
                       [.claude, .codex, .gemini, .grok])
    }

    func testHeadlineCountsAlwaysLoadedOnly() {
        let ledger = engine.ledger(home: home, project: nil, measured: nil)
        let onInvoke = ledger.items.filter(\.enabled).reduce(0) { $0 + $1.onInvokeTokens }
        XCTAssertGreaterThan(onInvoke, 0, "fixture has skill bodies")
        XCTAssertLessThan(ledger.alwaysTokens, onInvoke,
                          "bodies must not be folded into the headline")
    }

    /// A project stacks on top of the global baseline rather than replacing it.
    func testProjectOverlayIsAdditive() throws {
        let projectDir = home.appendingPathComponent("work/demo")
        try FileManager.default.createDirectory(
            at: projectDir, withIntermediateDirectories: true)
        try String(repeating: "p", count: 400)
            .write(to: projectDir.appendingPathComponent("CLAUDE.md"),
                   atomically: true, encoding: .utf8)

        let base = engine.ledger(home: home, project: nil, measured: nil)
        let withProject = engine.ledger(
            home: home,
            project: ProjectRef(name: "demo", path: projectDir),
            measured: nil)

        XCTAssertEqual(withProject.alwaysTokens, base.alwaysTokens + 100)
        XCTAssertTrue(withProject.items.contains {
            $0.scope == .project("demo") && $0.kind == .instructions
        })
    }

    /// The encoding is lossy, so only paths that exist are offered.
    func testProjectDiscoveryRejectsPathsThatDoNotExist() throws {
        let projects = home.appendingPathComponent(".claude/projects")
        let real = home.appendingPathComponent("work/demo")
        try FileManager.default.createDirectory(
            at: real, withIntermediateDirectories: true)

        let encoded = real.path.replacingOccurrences(of: "/", with: "-")
        try FileManager.default.createDirectory(
            at: projects.appendingPathComponent(encoded),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: projects.appendingPathComponent("-nope-not-here"),
            withIntermediateDirectories: true)

        let found = engine.projects(home: home)
        XCTAssertEqual(found.map(\.name), ["demo"])
    }

    func testMeasuredStartupIsCarriedThrough() {
        let stamp = Date(timeIntervalSince1970: 1_785_747_600)
        let ledger = engine.ledger(
            home: home, project: nil,
            measured: MeasuredStartup(cli: .claude, tokens: 70_752, at: stamp))
        XCTAssertEqual(ledger.measured?.tokens, 70_752)
    }

    // MARK: - decodePath edge cases
    //
    // The `~/.claude/projects` encoding replaces every "/" with "-", which is
    // lossy: a directory whose own name contains a hyphen is indistinguishable
    // from a path separator. These pin down the four cases the decoder must
    // get right — each one creates real directories under the fixture's temp
    // home (whose own path also contains hyphens, e.g. the UUID in
    // "quotabar-context-<uuid>", so these tests also exercise multi-hyphen
    // merging in the ancestry above the project itself).

    /// A project directory whose own name contains a hyphen must still
    /// resolve — the naive "merge with the previous accepted segment" fallback
    /// gets this wrong because the ambiguity is with the segment that comes
    /// AFTER, not before.
    func testProjectDiscoveryDecodesNameContainingHyphen() throws {
        let projects = home.appendingPathComponent(".claude/projects")
        let real = home.appendingPathComponent("work/my-app")
        try FileManager.default.createDirectory(
            at: real, withIntermediateDirectories: true)

        let encoded = real.path.replacingOccurrences(of: "/", with: "-")
        try FileManager.default.createDirectory(
            at: projects.appendingPathComponent(encoded),
            withIntermediateDirectories: true)

        let found = engine.projects(home: home)
        XCTAssertEqual(found.map(\.name), ["my-app"])
        // Compare `.path`, not the URL itself: Foundation appends a trailing
        // slash to a file URL that resolves to an existing directory, so the
        // decoded URL and a plain `appendingPathComponent` URL differ in
        // that one cosmetic respect even when they name the same directory.
        XCTAssertEqual(found.first?.path.path, real.path)
    }

    /// When both the "/" reading and the "-" reading exist on disk, the
    /// decoder must pick one deterministically rather than guess. It prefers
    /// the "/" reading (more directories, less merging) — documented on
    /// `ContextEngine.decodePath`.
    func testProjectDiscoveryPrefersSlashReadingWhenBothExist() throws {
        let projects = home.appendingPathComponent(".claude/projects")
        let deepReading = home.appendingPathComponent("work/my/project")
        let mergedReading = home.appendingPathComponent("work/my-project")
        try FileManager.default.createDirectory(
            at: deepReading, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: mergedReading, withIntermediateDirectories: true)

        let encoded = deepReading.path.replacingOccurrences(of: "/", with: "-")
        try FileManager.default.createDirectory(
            at: projects.appendingPathComponent(encoded),
            withIntermediateDirectories: true)

        let found = engine.projects(home: home)
        XCTAssertEqual(found.map(\.name), ["project"],
                       "must resolve to the deeper split, not \"my-project\"")
        XCTAssertEqual(found.first?.path.path, deepReading.path)
    }

    /// A directory that has since been deleted must yield nothing at all —
    /// never a truncated prefix of the original path.
    func testProjectDiscoveryDropsDeletedDirectoryEntirely() throws {
        let projects = home.appendingPathComponent(".claude/projects")
        // "work" exists; "work/ghost" never did.
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("work"),
            withIntermediateDirectories: true)
        let encoded = home.appendingPathComponent("work/ghost").path
            .replacingOccurrences(of: "/", with: "-")
        try FileManager.default.createDirectory(
            at: projects.appendingPathComponent(encoded),
            withIntermediateDirectories: true)

        XCTAssertTrue(engine.projects(home: home).isEmpty)
    }

    /// A trailing or doubled separator in the encoded name must not crash the
    /// decoder or produce a bogus partial path — it should still resolve the
    /// real directory the same as a cleanly-encoded name would.
    func testProjectDiscoveryToleratesTrailingAndDoubledSeparators() throws {
        let projects = home.appendingPathComponent(".claude/projects")
        let real = home.appendingPathComponent("work/demo")
        try FileManager.default.createDirectory(
            at: real, withIntermediateDirectories: true)

        let base = real.path.replacingOccurrences(of: "/", with: "-")
        try FileManager.default.createDirectory(
            at: projects.appendingPathComponent(base + "-"),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: projects.appendingPathComponent(
                base.replacingOccurrences(of: "-work-", with: "--work--")),
            withIntermediateDirectories: true)

        // Both variants decode to the same real directory, so the
        // deduplicated result reports it once.
        let found = engine.projects(home: home)
        XCTAssertEqual(found.map(\.name), ["demo"])
    }

    /// A sibling directory that shadows a shorter prefix must not shadow the
    /// longer one too: the greedy split has to backtrack, not give up.
    func testProjectDiscoveryBacktracksWhenSiblingShadowsLongerName() throws {
        let projects = home.appendingPathComponent(".claude/projects")
        let short = home.appendingPathComponent("h/dev")
        let long = home.appendingPathComponent("h/dev-tools")
        try FileManager.default.createDirectory(
            at: short, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: long, withIntermediateDirectories: true)

        let encoded = long.path.replacingOccurrences(of: "/", with: "-")
        try FileManager.default.createDirectory(
            at: projects.appendingPathComponent(encoded),
            withIntermediateDirectories: true)

        let found = engine.projects(home: home)
        XCTAssertEqual(found.map(\.name), ["dev-tools"])
        XCTAssertEqual(found.first?.path.path, long.path)
    }

    /// `fileExists` alone accepts regular files, not just directories. A
    /// project ref must never point at a file.
    func testProjectDiscoveryRejectsRegularFileTarget() throws {
        let projects = home.appendingPathComponent(".claude/projects")
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("work"),
            withIntermediateDirectories: true)
        try "not a directory".write(
            to: home.appendingPathComponent("work/demo"),
            atomically: true, encoding: .utf8)

        let encoded = home.appendingPathComponent("work/demo").path
            .replacingOccurrences(of: "/", with: "-")
        try FileManager.default.createDirectory(
            at: projects.appendingPathComponent(encoded),
            withIntermediateDirectories: true)

        XCTAssertTrue(engine.projects(home: home).isEmpty)
    }
}
