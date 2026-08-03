import XCTest
@testable import QuotaBar

final class ClaudeContextSourceTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = try ContextHomeFixture.make()
    }

    override func tearDown() {
        ContextHomeFixture.remove(home)
    }

    private func scan() -> [ContextItem] {
        ClaudeContextSource().scan(home: home, project: nil)
    }

    func testReadsGlobalInstructionsWholeFile() throws {
        let item = try XCTUnwrap(scan().first { $0.kind == .instructions })
        XCTAssertEqual(item.name, "CLAUDE.md")
        XCTAssertEqual(item.alwaysTokens, 100)   // 400 bytes / 4
        XCTAssertEqual(item.onInvokeTokens, 0)   // loaded in full, always
    }

    /// A skill's frontmatter is always loaded; its body only when invoked.
    /// Collapsing these into one number is the mistake this asserts against.
    func testSplitsSkillFrontmatterFromBody() throws {
        let item = try XCTUnwrap(scan().first { $0.kind == .skill && $0.name == "alpha" })
        XCTAssertEqual(item.detail, "Does the alpha thing.")
        XCTAssertGreaterThan(item.onInvokeTokens, item.alwaysTokens)
        XCTAssertLessThan(item.alwaysTokens, 30)
    }

    func testReportsSkillWithoutFrontmatterAsUnreadable() throws {
        let item = try XCTUnwrap(scan().first {
            $0.kind == .unreadable && $0.path.path.contains("broken")
        })
        XCTAssertTrue(item.path.path.contains("broken"))
    }

    /// A distinct failure mode from a missing frontmatter fence: the file
    /// exists but isn't valid UTF-8. A plain `String?` read returns nil
    /// identically for "absent" and "present but undecodable" — this must
    /// surface as `.unreadable`, not vanish the way "absent" correctly does.
    func testReportsUndecodableSkillAsUnreadable() throws {
        let item = try XCTUnwrap(scan().first {
            $0.kind == .unreadable && $0.path.path.contains("corrupt")
        })
        XCTAssertTrue(item.path.path.contains("corrupt"))
    }

    /// Same distinction, for instructions files. A missing CLAUDE.md is
    /// legitimately absent (see testMissingHomeYieldsNoItemsAndNoCrash); an
    /// undecodable one must surface instead of silently shrinking the total.
    /// `project.path` points at `home` itself: project instructions read
    /// `<project>/CLAUDE.md`, and the fixture's undecodable copy lives at
    /// exactly that path (the fixture root), distinct from the valid
    /// `.claude/CLAUDE.md` used for global instructions.
    func testReportsUndecodableInstructionsAsUnreadable() throws {
        let project = ProjectRef(name: "proj", path: home)
        let items = ClaudeContextSource().scan(home: home, project: project)
        let item = try XCTUnwrap(items.first { $0.kind == .unreadable && $0.name == "CLAUDE.md" })
        XCTAssertEqual(item.scope, .project("proj"))
    }

    /// Exercises all three enablement states so a regression in
    /// `enabled[key] ?? true` — in either direction — fails this test.
    func testFindsPluginSkillsInMarketplaceCache() throws {
        let items = scan().filter { $0.kind == .pluginSkill }
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })

        XCTAssertEqual(try XCTUnwrap(byName["beta"]).enabled, true,
                       "plug@mkt is explicitly enabled in settings.json")
        XCTAssertEqual(try XCTUnwrap(byName["gamma"]).enabled, false,
                       "off@mkt is explicitly disabled in settings.json")
        XCTAssertEqual(try XCTUnwrap(byName["delta"]).enabled, true,
                       "unlisted@mkt has no settings entry — absence means enabled")
    }

    /// An MCP server's schema exists only once the server runs, and QuotaBar
    /// must never run it. Reporting an invented number would be worse than
    /// reporting none.
    func testMCPServersAreListedWithoutAnInventedCost() {
        let servers = scan().filter { $0.kind == .mcpServer }
        XCTAssertEqual(servers.count, 2)
        for server in servers {
            XCTAssertEqual(server.alwaysTokens, 0)
            XCTAssertTrue(server.costUnmeasurable)
        }
    }

    func testMissingHomeYieldsNoItemsAndNoCrash() {
        let absent = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        XCTAssertTrue(ClaudeContextSource().scan(home: absent, project: nil).isEmpty)
    }
}
