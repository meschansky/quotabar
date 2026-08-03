import XCTest
@testable import QuotaBar

final class OtherContextSourceTests: XCTestCase {

    private var home: URL!

    override func setUpWithError() throws {
        home = try ContextHomeFixture.make()
    }

    override func tearDown() {
        ContextHomeFixture.remove(home)
    }

    func testCodexReadsAgentsFile() throws {
        let items = CodexContextSource().scan(home: home, project: nil)
        let doc = try XCTUnwrap(items.first { $0.kind == .instructions })
        XCTAssertEqual(doc.name, "AGENTS.md")
        XCTAssertEqual(doc.alwaysTokens, 50)   // 200 bytes / 4
    }

    /// A nested `[mcp_servers.node_repl.env]` table must not be counted as a
    /// second server.
    func testCodexCountsEachMCPServerOnce() {
        let servers = CodexContextSource().scan(home: home, project: nil)
            .filter { $0.kind == .mcpServer }
        XCTAssertEqual(servers.map(\.name).sorted(), ["node_repl", "supabase"])
    }

    func testGeminiReadsSkillsExtensionsAndServers() {
        let items = GeminiContextSource().scan(home: home, project: nil)
        XCTAssertEqual(items.filter { $0.kind == .skill }.map(\.name), ["gamma"])
        XCTAssertEqual(items.filter { $0.kind == .mcpServer }.map(\.name), ["one"])
        XCTAssertEqual(items.filter { $0.kind == .pluginSkill }.map(\.name),
                       ["conductor"])
    }

    func testGrokReadsServersAndPlugins() {
        let items = GrokContextSource().scan(home: home, project: nil)
        XCTAssertEqual(items.filter { $0.kind == .mcpServer }.map(\.name), ["drawio"])
        XCTAssertEqual(items.filter { $0.kind == .pluginSkill }.map(\.name), ["example"])
    }

    /// Grok ships no user instruction file. Inventing one would be a lie in
    /// the UI, so assert its absence.
    func testGrokHasNoInstructionFile() {
        let items = GrokContextSource().scan(home: home, project: nil)
        XCTAssertTrue(items.filter { $0.kind == .instructions }.isEmpty)
    }

    func testEverySourceSurvivesAnAbsentHome() {
        let absent = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        for source in [CodexContextSource() as any ContextSource,
                       GeminiContextSource(), GrokContextSource()] {
            XCTAssertTrue(source.scan(home: absent, project: nil).isEmpty)
        }
    }

    // MARK: - Undecodable files surface as `.unreadable`, not silently

    /// `ContextFile.read(at:)` distinguishes "absent" from "present but
    /// undecodable" so a broken config can't quietly shrink the total. Every
    /// new source must preserve that for its own instruction and config
    /// files, the same way `ClaudeContextSourceTests` proves it for Claude.

    func testCodexReportsUndecodableAgentsAsUnreadable() throws {
        let bad = try ContextHomeFixture.makeWithUnreadableFile(at: ".codex/AGENTS.md")
        defer { ContextHomeFixture.remove(bad) }
        let items = CodexContextSource().scan(home: bad, project: nil)
        let item = try XCTUnwrap(items.first { $0.kind == .unreadable })
        XCTAssertEqual(item.name, "AGENTS.md")
    }

    func testCodexReportsUndecodableConfigAsUnreadable() throws {
        let bad = try ContextHomeFixture.makeWithUnreadableFile(at: ".codex/config.toml")
        defer { ContextHomeFixture.remove(bad) }
        let items = CodexContextSource().scan(home: bad, project: nil)
        XCTAssertTrue(items.contains { $0.kind == .unreadable && $0.name == "config.toml" })
        XCTAssertTrue(items.filter { $0.kind == .mcpServer }.isEmpty)
    }

    func testGeminiReportsUndecodableInstructionsAsUnreadable() throws {
        let bad = try ContextHomeFixture.makeWithUnreadableFile(at: ".gemini/GEMINI.md")
        defer { ContextHomeFixture.remove(bad) }
        let items = GeminiContextSource().scan(home: bad, project: nil)
        let item = try XCTUnwrap(items.first { $0.kind == .unreadable })
        XCTAssertEqual(item.name, "GEMINI.md")
    }

    func testGeminiReportsUndecodableSettingsAsUnreadable() throws {
        let bad = try ContextHomeFixture.makeWithUnreadableFile(at: ".gemini/settings.json")
        defer { ContextHomeFixture.remove(bad) }
        let items = GeminiContextSource().scan(home: bad, project: nil)
        XCTAssertTrue(items.contains { $0.kind == .unreadable && $0.name == "settings.json" })
        XCTAssertTrue(items.filter { $0.kind == .mcpServer }.isEmpty)
    }

    func testGrokReportsUndecodableConfigAsUnreadable() throws {
        let bad = try ContextHomeFixture.makeWithUnreadableFile(at: ".grok/config.toml")
        defer { ContextHomeFixture.remove(bad) }
        let items = GrokContextSource().scan(home: bad, project: nil)
        XCTAssertTrue(items.contains { $0.kind == .unreadable && $0.name == "config.toml" })
        XCTAssertTrue(items.filter { $0.kind == .mcpServer }.isEmpty)
    }
}
