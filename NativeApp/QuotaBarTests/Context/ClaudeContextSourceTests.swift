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
        let item = try XCTUnwrap(scan().first { $0.kind == .unreadable })
        XCTAssertTrue(item.path.path.contains("broken"))
    }

    func testFindsPluginSkillsInMarketplaceCache() throws {
        let item = try XCTUnwrap(scan().first { $0.kind == .pluginSkill })
        XCTAssertEqual(item.name, "beta")
        XCTAssertTrue(item.enabled, "plug@mkt is enabled in settings.json")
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
