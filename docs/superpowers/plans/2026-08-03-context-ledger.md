# Context Ledger Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A read-only audit inside QuotaBar showing what each AI CLI loads before the user types — skills, plugins, MCP servers, instruction files — with token cost attributed to each and unused items flagged.

**Architecture:** One `ContextSource` per CLI behind a protocol, exactly mirroring the existing `UsageProvider` shape. A pure `ContextEngine` merges their output into a `ContextLedger`. A pure `Equatable` `ContextPresentation` feeds new dashboard pages. An opt-in `SessionEvidence` actor scans Claude transcripts for real token totals and last-used dates. No source ever writes; nothing makes a network call.

**Tech Stack:** Swift 6 (strict concurrency `complete`), SwiftUI, XCTest, existing SQLite wrapper, XcodeGen. No new dependencies.

## Global Constraints

- Deployment target macOS 13. `ImageRenderer`, `SettingsLink` guards already in place.
- Swift 6 strict concurrency: every new type crossing an isolation boundary is `Sendable`.
- **Nothing under `~/.claude`, `~/.codex`, `~/.gemini`, `~/.grok` is ever opened for writing, renamed, moved or deleted.**
- No network call of any kind from any file in `Context/`.
- Every source takes an injected `home: URL`. Tests never read the real home directory.
- Estimated figures carry `~`; measured figures do not. Same convention as Gemini's `~41%`.
- Commit author `bbastia <biswajitbastia2@gmail.com>`. No AI attribution trailer.
- Run from `NativeApp/`: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO`

## Spec corrections found while planning

**1. MCP schema cost is not measurable.** The spec calls MCP tool schemas "usually the largest line item". **QuotaBar cannot measure them.** A config entry holds only a command or URL; the schema exists solely after the server is launched, and launching arbitrary commands from a quota meter is out of the question.

So v1 shows MCP servers **without a token figure**, labelled *"cost not measurable without running the server"*, and leans on the two things that are honest: the measured session total, and the unused-server flag from evidence. `"10 servers, 6 unused in 30 days"` is actionable without inventing a number. Tasks 2, 3 and 7 encode this.

**2. The advisor line lives on the Context page, not in the menu bar.** The spec put it in "the existing advisor output". The dropdown already renders 554pt tall with four providers, and the brainstorm rejected approach C for exactly that reason. Putting it there would contradict a decision already made. `ContextPresentation.advisorLine` is therefore surfaced on the Context overview (Task 8) and nowhere else. If it should also appear in the dropdown, that is a deliberate follow-up with a layout budget, not a line squeezed in.

---

### Task 1: Domain model and token estimator

**Files:**
- Create: `NativeApp/QuotaBar/Context/ContextModels.swift`
- Create: `NativeApp/QuotaBar/Context/TokenEstimator.swift`
- Test: `NativeApp/QuotaBarTests/Context/TokenEstimatorTests.swift`

**Interfaces:**
- Consumes: `ProviderID` from `Domain/ProviderID.swift`.
- Produces: `ContextKind`, `LoadTiming`, `Scope`, `ProjectRef`, `ContextItem`, `MeasuredStartup`, `ContextLedger`, `TokenEstimator.tokens(bytes:)`, `TokenEstimator.tokens(of:)`.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import QuotaBar

final class TokenEstimatorTests: XCTestCase {

    func testEstimatesFourBytesPerToken() {
        XCTAssertEqual(TokenEstimator.tokens(bytes: 4_000), 1_000)
    }

    /// Rounds up: a 1-byte file costs a token, not zero.
    func testRoundsPartialTokensUp() {
        XCTAssertEqual(TokenEstimator.tokens(bytes: 1), 1)
        XCTAssertEqual(TokenEstimator.tokens(bytes: 5), 2)
    }

    func testEmptyInputCostsNothing() {
        XCTAssertEqual(TokenEstimator.tokens(bytes: 0), 0)
        XCTAssertEqual(TokenEstimator.tokens(of: ""), 0)
    }

    /// Multi-byte characters are counted by UTF-8 bytes, not Character count.
    func testCountsUTF8BytesNotCharacters() {
        XCTAssertEqual(TokenEstimator.tokens(of: "😀😀😀😀"), 4) // 16 bytes
    }

    /// The ledger must never present always-loaded and on-invoke as one number.
    func testLedgerKeepsAlwaysAndOnInvokeSeparate() {
        let ledger = ContextLedger(items: [
            ContextItem(cli: .claude, kind: .skill, name: "a", detail: "",
                        path: URL(fileURLWithPath: "/a"),
                        alwaysTokens: 40, onInvokeTokens: 9_000,
                        enabled: true, scope: .global),
        ], scope: .global, measured: nil)

        XCTAssertEqual(ledger.alwaysTokens, 40)
        XCTAssertEqual(ledger.onInvokeTokens, 9_000)
    }

    func testDisabledItemsCostNothing() {
        let ledger = ContextLedger(items: [
            ContextItem(cli: .claude, kind: .pluginSkill, name: "off", detail: "",
                        path: URL(fileURLWithPath: "/off"),
                        alwaysTokens: 40, onInvokeTokens: 100,
                        enabled: false, scope: .global),
        ], scope: .global, measured: nil)

        XCTAssertEqual(ledger.alwaysTokens, 0)
        XCTAssertEqual(ledger.onInvokeTokens, 0)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/TokenEstimatorTests CODE_SIGNING_ALLOWED=NO`

Expected: build failure — `cannot find 'TokenEstimator' in scope`.

- [ ] **Step 3: Write minimal implementation**

`NativeApp/QuotaBar/Context/TokenEstimator.swift`:

```swift
import Foundation

/// Converts bytes to an approximate token count.
///
/// No vendor ships a local tokenizer, and asking an API to count would spend
/// the very quota this app exists to protect. Four bytes per token is the
/// widely-used approximation for English prose and code; every figure derived
/// from it is presented with a `~`, the same way Gemini's inferred percentages
/// already are.
enum TokenEstimator {
    static let bytesPerToken = 4

    static func tokens(bytes: Int) -> Int {
        guard bytes > 0 else { return 0 }
        return (bytes + bytesPerToken - 1) / bytesPerToken
    }

    static func tokens(of text: String) -> Int {
        tokens(bytes: text.utf8.count)
    }
}
```

`NativeApp/QuotaBar/Context/ContextModels.swift`:

```swift
import Foundation

/// What kind of thing is occupying context.
enum ContextKind: String, Codable, Sendable, CaseIterable {
    case instructions, skill, pluginSkill, mcpServer, agent, command, hook
    /// Found but unparseable. Present so a broken config reads as "could not
    /// read this" rather than silently shrinking the total.
    case unreadable
}

/// When a cost is paid. The distinction is the point of the whole feature.
enum LoadTiming: Sendable { case always, onInvoke }

/// Global configuration, or one project stacked on top of it.
enum Scope: Equatable, Hashable, Sendable {
    case global
    case project(String)
}

/// A project the user has actually worked in.
struct ProjectRef: Equatable, Hashable, Sendable {
    let name: String
    let path: URL
}

/// One thing loaded by one CLI.
struct ContextItem: Equatable, Identifiable, Sendable {
    let cli: ProviderID
    let kind: ContextKind
    let name: String
    /// The item's own description, verbatim. Never paraphrased.
    let detail: String
    let path: URL
    /// Billed on every request.
    let alwaysTokens: Int
    /// Billed only when the model reaches for it.
    let onInvokeTokens: Int
    let enabled: Bool
    let scope: Scope
    /// Nil unless session evidence is enabled.
    var lastUsed: Date?
    /// True when the cost genuinely cannot be determined — MCP servers, whose
    /// schemas exist only once the server is running.
    var costUnmeasurable: Bool = false

    var id: String { "\(cli.rawValue)|\(kind.rawValue)|\(path.path)|\(name)" }
}

/// Vendor-reported startup cost, read from a transcript's own `usage` record.
struct MeasuredStartup: Equatable, Sendable {
    let cli: ProviderID
    let tokens: Int
    let at: Date
}

/// Everything one scan found.
struct ContextLedger: Equatable, Sendable {
    let items: [ContextItem]
    let scope: Scope
    /// Nil unless evidence is enabled and a session was found.
    let measured: MeasuredStartup?

    private var counted: [ContextItem] { items.filter(\.enabled) }

    var alwaysTokens: Int { counted.reduce(0) { $0 + $1.alwaysTokens } }
    var onInvokeTokens: Int { counted.reduce(0) { $0 + $1.onInvokeTokens } }

    func items(for cli: ProviderID) -> [ContextItem] {
        items.filter { $0.cli == cli }
    }

    func items(kind: ContextKind) -> [ContextItem] {
        items.filter { $0.kind == kind }
    }

    func alwaysTokens(for cli: ProviderID) -> Int {
        counted.filter { $0.cli == cli }.reduce(0) { $0 + $1.alwaysTokens }
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 6 tests.

- [ ] **Step 5: Commit**

```bash
git add NativeApp/QuotaBar/Context NativeApp/QuotaBarTests/Context
git commit -m "feat: context ledger domain model and token estimator"
```

---

### Task 2: Source protocol, fixture home builder, Claude source

**Files:**
- Create: `NativeApp/QuotaBar/Context/ContextSource.swift`
- Create: `NativeApp/QuotaBar/Context/ClaudeContextSource.swift`
- Create: `NativeApp/QuotaBarTests/Context/ContextHomeFixture.swift`
- Test: `NativeApp/QuotaBarTests/Context/ClaudeContextSourceTests.swift`

**Interfaces:**
- Consumes: Task 1's `ContextItem`, `ContextKind`, `Scope`, `ProjectRef`, `TokenEstimator`.
- Produces: `protocol ContextSource { var cli: ProviderID { get }; func scan(home: URL, project: ProjectRef?) -> [ContextItem] }`, `ClaudeContextSource()`, and the test helper `ContextHomeFixture.make()` returning a temp-directory `URL`.

The fixture tree is **built in code into a temp directory**, not checked in as bundle resources. Resource folders flatten during the copy phase, which would destroy the nested layout the parsers exist to walk.

- [ ] **Step 1: Write the failing test**

`NativeApp/QuotaBarTests/Context/ContextHomeFixture.swift`:

```swift
import Foundation

/// Builds a synthetic home directory so tests never read the real one.
///
/// Written to a temp directory rather than checked in as bundle resources:
/// Xcode's resource copy flattens folder structure, and the nested layout is
/// precisely what these parsers exist to walk.
enum ContextHomeFixture {

    static func make() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("quotabar-context-\(UUID().uuidString)")

        try write(root, ".claude/CLAUDE.md", String(repeating: "g", count: 400))

        try write(root, ".claude/skills/alpha/SKILL.md", """
            ---
            name: alpha
            description: Does the alpha thing.
            ---

            \(String(repeating: "b", count: 800))
            """)

        // No frontmatter: must be reported, not skipped.
        try write(root, ".claude/skills/broken/SKILL.md", "no frontmatter here")

        try write(root,
                  ".claude/plugins/cache/mkt/plug/1.0.0/skills/beta/SKILL.md", """
            ---
            name: beta
            description: A plugin skill.
            ---

            body
            """)

        try write(root, ".claude/settings.json", """
            {"enabledPlugins": {"plug@mkt": true, "off@mkt": false}}
            """)

        try write(root, ".claude.json", """
            {"mcpServers": {"drawio": {"command": "npx"},
                            "docs": {"url": "https://example.invalid"}}}
            """)

        try write(root, ".claude/agents/reviewer.md", """
            ---
            name: reviewer
            description: Reviews things.
            ---

            \(String(repeating: "c", count: 200))
            """)

        return root
    }

    static func remove(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
    }

    private static func write(_ root: URL, _ path: String, _ body: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: url, atomically: true, encoding: .utf8)
    }
}
```

`NativeApp/QuotaBarTests/Context/ClaudeContextSourceTests.swift`:

```swift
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
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/ClaudeContextSourceTests CODE_SIGNING_ALLOWED=NO`

Expected: build failure — `cannot find 'ClaudeContextSource' in scope`.

- [ ] **Step 3: Write minimal implementation**

`NativeApp/QuotaBar/Context/ContextSource.swift`:

```swift
import Foundation

/// One CLI's on-disk configuration, read and never written.
///
/// `home` is injected rather than read from the environment so tests operate
/// on a synthetic tree and can never touch the developer's real setup.
protocol ContextSource: Sendable {
    var cli: ProviderID { get }
    func scan(home: URL, project: ProjectRef?) -> [ContextItem]
}

/// Shared file reading. Every function here is read-only by construction.
enum ContextFile {

    static func text(at url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    static func directories(in url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey]))?
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
    }

    /// Splits a `SKILL.md` into its YAML frontmatter and body.
    ///
    /// Returns nil when the leading `---` fence is absent, which the caller
    /// surfaces as `.unreadable` rather than skipping silently.
    static func frontmatter(_ text: String) -> (yaml: String, body: String)? {
        guard text.hasPrefix("---") else { return nil }
        let rest = text.dropFirst(3)
        guard let close = rest.range(of: "\n---") else { return nil }
        return (String(rest[rest.startIndex..<close.lowerBound]),
                String(rest[close.upperBound...]))
    }

    /// Pulls `description: ...` out of frontmatter without a YAML parser:
    /// these files carry a handful of scalar keys and nothing nested.
    static func value(_ key: String, in yaml: String) -> String? {
        for line in yaml.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\(key):") else { continue }
            var value = trimmed.dropFirst(key.count + 1)
                .trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count > 1 {
                value = String(value.dropFirst().dropLast())
            }
            return value
        }
        return nil
    }
}
```

`NativeApp/QuotaBar/Context/ClaudeContextSource.swift`:

```swift
import Foundation

/// Reads `~/.claude` and `~/.claude.json`.
struct ClaudeContextSource: ContextSource {
    let cli = ProviderID.claude

    func scan(home: URL, project: ProjectRef?) -> [ContextItem] {
        let root = home.appendingPathComponent(".claude")
        var items: [ContextItem] = []

        items += instructions(root.appendingPathComponent("CLAUDE.md"), scope: .global)
        items += skills(in: root.appendingPathComponent("skills"),
                        kind: .skill, enabled: true)
        items += pluginSkills(root: root)
        items += mcpServers(home.appendingPathComponent(".claude.json"))
        items += skills(in: root.appendingPathComponent("agents"),
                        kind: .agent, enabled: true)

        if let project {
            items += instructions(project.path.appendingPathComponent("CLAUDE.md"),
                                  scope: .project(project.name))
        }
        return items
    }

    private func instructions(_ url: URL, scope: Scope) -> [ContextItem] {
        guard let text = ContextFile.text(at: url) else { return [] }
        return [ContextItem(
            cli: cli, kind: .instructions, name: url.lastPathComponent,
            detail: "Loaded in full on every request", path: url,
            alwaysTokens: TokenEstimator.tokens(of: text), onInvokeTokens: 0,
            enabled: true, scope: scope)]
    }

    /// Skills and agents share a layout: a directory per item holding a
    /// markdown file with YAML frontmatter.
    private func skills(in directory: URL,
                        kind: ContextKind,
                        enabled: Bool) -> [ContextItem] {
        var items: [ContextItem] = []
        for entry in ContextFile.directories(in: directory) {
            let file = entry.appendingPathComponent("SKILL.md")
            if let item = skill(at: file, name: entry.lastPathComponent,
                                kind: kind, enabled: enabled) {
                items.append(item)
            }
        }
        // Agents are flat `.md` files rather than directories.
        let flat = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        for file in flat {
            if let item = skill(at: file,
                                name: file.deletingPathExtension().lastPathComponent,
                                kind: kind, enabled: enabled) {
                items.append(item)
            }
        }
        return items
    }

    private func skill(at file: URL, name: String,
                       kind: ContextKind, enabled: Bool) -> ContextItem? {
        guard let text = ContextFile.text(at: file) else { return nil }
        guard let parts = ContextFile.frontmatter(text) else {
            return ContextItem(
                cli: cli, kind: .unreadable, name: name,
                detail: "No YAML frontmatter — cannot tell what this loads",
                path: file, alwaysTokens: 0, onInvokeTokens: 0,
                enabled: enabled, scope: .global)
        }
        return ContextItem(
            cli: cli, kind: kind, name: name,
            detail: ContextFile.value("description", in: parts.yaml) ?? "",
            path: file,
            alwaysTokens: TokenEstimator.tokens(of: parts.yaml),
            onInvokeTokens: TokenEstimator.tokens(of: parts.body),
            enabled: enabled, scope: .global)
    }

    /// Plugin skills live at
    /// `plugins/cache/<marketplace>/<plugin>/<version>/skills/<name>/SKILL.md`.
    private func pluginSkills(root: URL) -> [ContextItem] {
        let enabled = enabledPlugins(root.appendingPathComponent("settings.json"))
        let cache = root.appendingPathComponent("plugins/cache")
        var items: [ContextItem] = []

        for marketplace in ContextFile.directories(in: cache) {
            for plugin in ContextFile.directories(in: marketplace) {
                let key = "\(plugin.lastPathComponent)@\(marketplace.lastPathComponent)"
                // Absent from settings means enabled: only explicit false disables.
                let on = enabled[key] ?? true
                for version in ContextFile.directories(in: plugin) {
                    items += skills(in: version.appendingPathComponent("skills"),
                                    kind: .pluginSkill, enabled: on)
                }
            }
        }
        return items
    }

    private func enabledPlugins(_ url: URL) -> [String: Bool] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = root["enabledPlugins"] as? [String: Bool]
        else { return [:] }
        return plugins
    }

    /// Listed, never costed. A server's tool schema exists only once the
    /// server is running, and QuotaBar will not run other people's commands.
    private func mcpServers(_ url: URL) -> [ContextItem] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any]
        else { return [] }

        return servers.keys.sorted().map { name in
            ContextItem(
                cli: cli, kind: .mcpServer, name: name,
                detail: "Tool schemas load on every request",
                path: url, alwaysTokens: 0, onInvokeTokens: 0,
                enabled: true, scope: .global, costUnmeasurable: true)
        }
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 6 tests.

- [ ] **Step 5: Commit**

```bash
git add NativeApp/QuotaBar/Context NativeApp/QuotaBarTests/Context
git commit -m "feat: read Claude skills, plugins, MCP servers and instructions"
```

---

### Task 3: Codex, Gemini and Grok sources

**Files:**
- Create: `NativeApp/QuotaBar/Context/CodexContextSource.swift`
- Create: `NativeApp/QuotaBar/Context/GeminiContextSource.swift`
- Create: `NativeApp/QuotaBar/Context/GrokContextSource.swift`
- Modify: `NativeApp/QuotaBarTests/Context/ContextHomeFixture.swift`
- Test: `NativeApp/QuotaBarTests/Context/OtherContextSourceTests.swift`

**Interfaces:**
- Consumes: Task 2's `ContextSource`, `ContextFile`, Task 1's models.
- Produces: `CodexContextSource()`, `GeminiContextSource()`, `GrokContextSource()`.

Codex and Grok store MCP servers in TOML. Foundation has no TOML parser and the spec forbids new dependencies, so both use a deliberately narrow scanner: it recognises `[mcp_servers.<name>]` section headers and nothing else. That is all this feature needs from those files, and a narrow reader cannot mis-parse the parts it ignores.

- [ ] **Step 1: Write the failing test**

Append to `ContextHomeFixture.make()`, before `return root`:

```swift
        try write(root, ".codex/AGENTS.md", String(repeating: "x", count: 200))
        try write(root, ".codex/config.toml", """
            [features]
            enabled = true

            [mcp_servers.supabase]
            command = "npx"

            [mcp_servers.node_repl]
            command = "node"

            [mcp_servers.node_repl.env]
            DEBUG = "1"
            """)

        try write(root, ".gemini/GEMINI.md", String(repeating: "y", count: 100))
        try write(root, ".gemini/skills/gamma/SKILL.md", """
            ---
            name: gamma
            description: A Gemini skill.
            ---

            body
            """)
        try write(root, ".gemini/settings.json", """
            {"mcpServers": {"one": {"command": "a"}}}
            """)
        try write(root, ".gemini/extensions/conductor/gemini-extension.json", """
            {"name": "conductor", "version": "0.4.1"}
            """)
        try write(root, ".gemini/extensions/extension-enablement.json", """
            {"conductor": {"overrides": ["/Users/someone/*"]}}
            """)

        try write(root, ".grok/config.toml", """
            [models]
            default = "grok-4.5"

            [mcp_servers.drawio]
            command = "npx"
            """)
        try write(root, ".grok/installed-plugins/example/plugin.json", """
            {"name": "example"}
            """)
```

`NativeApp/QuotaBarTests/Context/OtherContextSourceTests.swift`:

```swift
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
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/OtherContextSourceTests CODE_SIGNING_ALLOWED=NO`

Expected: build failure — `cannot find 'CodexContextSource' in scope`.

- [ ] **Step 3: Write minimal implementation**

Add to `ContextSource.swift`:

```swift
extension ContextFile {

    /// Names of `[mcp_servers.<name>]` tables in a TOML file.
    ///
    /// Deliberately narrow rather than a TOML parser: it matches this one
    /// header shape and ignores everything else, so it cannot mis-read the
    /// parts of the file it has no business reading. Nested tables such as
    /// `[mcp_servers.foo.env]` collapse onto their parent.
    static func mcpServerNames(inTOMLAt url: URL) -> [String] {
        guard let text = text(at: url) else { return [] }
        var names: Set<String> = []
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("[mcp_servers."), trimmed.hasSuffix("]"),
                  !trimmed.hasPrefix("[[") else { continue }
            let body = trimmed.dropFirst("[mcp_servers.".count).dropLast()
            if let name = body.split(separator: ".").first, !name.isEmpty {
                names.insert(String(name))
            }
        }
        return names.sorted()
    }

    /// Names of `mcpServers` keys in a JSON file.
    static func mcpServerNames(inJSONAt url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = root["mcpServers"] as? [String: Any]
        else { return [] }
        return servers.keys.sorted()
    }

    /// The shared shape for a listed-but-uncosted MCP server.
    static func mcpItem(cli: ProviderID, name: String, path: URL) -> ContextItem {
        ContextItem(
            cli: cli, kind: .mcpServer, name: name,
            detail: "Tool schemas load on every request",
            path: path, alwaysTokens: 0, onInvokeTokens: 0,
            enabled: true, scope: .global, costUnmeasurable: true)
    }

    /// The shared shape for an instruction file loaded in full.
    static func instructionItem(cli: ProviderID, url: URL, scope: Scope) -> [ContextItem] {
        guard let text = text(at: url) else { return [] }
        return [ContextItem(
            cli: cli, kind: .instructions, name: url.lastPathComponent,
            detail: "Loaded in full on every request", path: url,
            alwaysTokens: TokenEstimator.tokens(of: text), onInvokeTokens: 0,
            enabled: true, scope: scope)]
    }

}
```

**Then remove the duplication Task 2 left behind.** `ClaudeContextSource` currently owns private `skills(in:kind:enabled:)` and `skill(at:name:kind:enabled:)`. Gemini needs the identical logic, and two copies of a parser is exactly the drift this codebase avoids. **Move** both methods onto `ContextFile` as one shared helper, generalised over `cli`:

```swift
extension ContextFile {

    /// A directory of `<name>/SKILL.md` items, plus flat `<name>.md` files.
    /// Claude uses both shapes (skills are directories, agents are files);
    /// Gemini uses only the first.
    static func skillItems(cli: ProviderID, in directory: URL,
                           kind: ContextKind, enabled: Bool = true) -> [ContextItem] {
        let nested = directories(in: directory).map {
            ($0.appendingPathComponent("SKILL.md"), $0.lastPathComponent)
        }
        let flat = ((try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ($0, $0.deletingPathExtension().lastPathComponent) }

        return (nested + flat).compactMap { file, name in
            skillItem(cli: cli, at: file, name: name, kind: kind, enabled: enabled)
        }
    }

    static func skillItem(cli: ProviderID, at file: URL, name: String,
                          kind: ContextKind, enabled: Bool) -> ContextItem? {
        guard let body = text(at: file) else { return nil }
        guard let parts = frontmatter(body) else {
            return ContextItem(
                cli: cli, kind: .unreadable, name: name,
                detail: "No YAML frontmatter — cannot tell what this loads",
                path: file, alwaysTokens: 0, onInvokeTokens: 0,
                enabled: enabled, scope: .global)
        }
        return ContextItem(
            cli: cli, kind: kind, name: name,
            detail: value("description", in: parts.yaml) ?? "", path: file,
            alwaysTokens: TokenEstimator.tokens(of: parts.yaml),
            onInvokeTokens: TokenEstimator.tokens(of: parts.body),
            enabled: enabled, scope: .global)
    }
}
```

Then delete `ClaudeContextSource.skills(in:kind:enabled:)` and
`ClaudeContextSource.skill(at:name:kind:enabled:)`, replacing every call with
`ContextFile.skillItems(cli: cli, in:, kind:, enabled:)`. Task 2's tests must
still pass unchanged — that is the proof the move preserved behaviour.

`CodexContextSource.swift`:

```swift
import Foundation

/// Reads `~/.codex`.
struct CodexContextSource: ContextSource {
    let cli = ProviderID.codex

    func scan(home: URL, project: ProjectRef?) -> [ContextItem] {
        let root = home.appendingPathComponent(".codex")
        let config = root.appendingPathComponent("config.toml")

        var items = ContextFile.instructionItem(
            cli: cli, url: root.appendingPathComponent("AGENTS.md"), scope: .global)

        items += ContextFile.mcpServerNames(inTOMLAt: config).map {
            ContextFile.mcpItem(cli: cli, name: $0, path: config)
        }

        if let project {
            items += ContextFile.instructionItem(
                cli: cli, url: project.path.appendingPathComponent("AGENTS.md"),
                scope: .project(project.name))
        }
        return items
    }
}
```

`GeminiContextSource.swift`:

```swift
import Foundation

/// Reads `~/.gemini`.
struct GeminiContextSource: ContextSource {
    let cli = ProviderID.gemini

    func scan(home: URL, project: ProjectRef?) -> [ContextItem] {
        let root = home.appendingPathComponent(".gemini")
        let settings = root.appendingPathComponent("settings.json")

        var items = ContextFile.instructionItem(
            cli: cli, url: root.appendingPathComponent("GEMINI.md"), scope: .global)

        items += ContextFile.skillItems(
            cli: cli, in: root.appendingPathComponent("skills"), kind: .skill)

        items += ContextFile.mcpServerNames(inJSONAt: settings).map {
            ContextFile.mcpItem(cli: cli, name: $0, path: settings)
        }

        items += extensions(root.appendingPathComponent("extensions"))

        if let project {
            items += ContextFile.instructionItem(
                cli: cli, url: project.path.appendingPathComponent("GEMINI.md"),
                scope: .project(project.name))
        }
        return items
    }

    /// An extension is a directory holding `gemini-extension.json`.
    private func extensions(_ directory: URL) -> [ContextItem] {
        ContextFile.directories(in: directory).compactMap { entry in
            let manifest = entry.appendingPathComponent("gemini-extension.json")
            guard let data = try? Data(contentsOf: manifest),
                  let root = try? JSONSerialization.jsonObject(with: data)
                    as? [String: Any]
            else { return nil }
            let version = root["version"] as? String ?? "unknown"
            return ContextItem(
                cli: cli, kind: .pluginSkill,
                name: root["name"] as? String ?? entry.lastPathComponent,
                detail: "Extension \(version)", path: manifest,
                alwaysTokens: 0, onInvokeTokens: 0,
                enabled: true, scope: .global, costUnmeasurable: true)
        }
    }
}
```

`GrokContextSource.swift`:

```swift
import Foundation

/// Reads `~/.grok`. Grok exposes no user instruction file, so none is reported.
struct GrokContextSource: ContextSource {
    let cli = ProviderID.grok

    func scan(home: URL, project: ProjectRef?) -> [ContextItem] {
        let root = home.appendingPathComponent(".grok")
        let config = root.appendingPathComponent("config.toml")

        var items = ContextFile.mcpServerNames(inTOMLAt: config).map {
            ContextFile.mcpItem(cli: cli, name: $0, path: config)
        }

        items += ContextFile.directories(
            in: root.appendingPathComponent("installed-plugins")
        ).map { entry in
            ContextItem(
                cli: cli, kind: .pluginSkill, name: entry.lastPathComponent,
                detail: "Installed plugin", path: entry,
                alwaysTokens: 0, onInvokeTokens: 0,
                enabled: true, scope: .global, costUnmeasurable: true)
        }
        return items
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 6 tests.

- [ ] **Step 5: Commit**

```bash
git add NativeApp/QuotaBar/Context NativeApp/QuotaBarTests/Context
git commit -m "feat: read Codex, Gemini and Grok context configuration"
```

---

### Task 4: Context engine and project discovery

**Files:**
- Create: `NativeApp/QuotaBar/Context/ContextEngine.swift`
- Test: `NativeApp/QuotaBarTests/Context/ContextEngineTests.swift`

**Interfaces:**
- Consumes: all four sources from Tasks 2–3.
- Produces: `ContextEngine(sources:)`, `ContextEngine.ledger(home:project:measured:)`, `ContextEngine.projects(home:)`.

Project discovery decodes the directory names under `~/.claude/projects`, which encode a filesystem path with `/` replaced by `-`. That encoding is lossy — a real hyphen is indistinguishable from a separator — so a candidate path is accepted only if it exists on disk.

- [ ] **Step 1: Write the failing test**

```swift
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
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/ContextEngineTests CODE_SIGNING_ALLOWED=NO`

Expected: build failure — `cannot find 'ContextEngine' in scope`.

- [ ] **Step 3: Write minimal implementation**

```swift
import Foundation

/// Merges every CLI's configuration into one ledger. Pure over its inputs.
struct ContextEngine: Sendable {

    let sources: [any ContextSource]

    init(sources: [any ContextSource] = [
        ClaudeContextSource(), CodexContextSource(),
        GeminiContextSource(), GrokContextSource(),
    ]) {
        self.sources = sources
    }

    func ledger(home: URL,
                project: ProjectRef?,
                measured: MeasuredStartup?) -> ContextLedger {
        ContextLedger(
            items: sources.flatMap { $0.scan(home: home, project: project) },
            scope: project.map { .project($0.name) } ?? .global,
            measured: measured)
    }

    /// Projects the user has actually worked in, read from the directory names
    /// under `~/.claude/projects`. The disk is never crawled.
    ///
    /// Those names encode a path with `/` rewritten to `-`, which is lossy: a
    /// directory legitimately containing a hyphen decodes ambiguously. Rather
    /// than guess, every candidate split is tested against the filesystem and
    /// only an existing directory is offered.
    func projects(home: URL) -> [ProjectRef] {
        let root = home.appendingPathComponent(".claude/projects")
        return ContextFile.directories(in: root)
            .compactMap { Self.decodePath($0.lastPathComponent) }
            .sorted { $0.name < $1.name }
    }

    private static func decodePath(_ encoded: String) -> ProjectRef? {
        // Rebuild left to right, re-joining segments with "-" whenever the
        // "/" reading does not exist on disk.
        let segments = encoded.split(separator: "-", omittingEmptySubsequences: false)
        var path = ""
        for segment in segments where !segment.isEmpty {
            let asDirectory = path + "/" + segment
            if FileManager.default.fileExists(atPath: asDirectory) {
                path = asDirectory
            } else if !path.isEmpty,
                      FileManager.default.fileExists(atPath: path + "-" + segment) {
                path += "-" + segment
            } else {
                return nil
            }
        }
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        return ProjectRef(name: url.lastPathComponent, path: url)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 5 tests.

- [ ] **Step 5: Commit**

```bash
git add NativeApp/QuotaBar/Context NativeApp/QuotaBarTests/Context
git commit -m "feat: merge every CLI into one context ledger"
```

---

### Task 5: Read-only and diagnostics guarantees

**Files:**
- Test: `NativeApp/QuotaBarTests/Context/ContextSafetyTests.swift`

**Interfaces:**
- Consumes: Task 4's `ContextEngine`, existing `DiagnosticsExporter`.
- Produces: no production code. This task exists so a reviewer can reject a change that breaks the promise printed on the website.

- [ ] **Step 1: Write the failing test**

```swift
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
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/ContextSafetyTests CODE_SIGNING_ALLOWED=NO`

Expected: FAIL on `testScanningModifiesNothingOnDisk` only if a source writes; the other two should pass immediately. All three passing on the first run is the correct outcome here — this task adds no production code, it locks in behaviour Tasks 2–4 already have.

- [ ] **Step 3: If any assertion fails, fix the source, not the test**

A failure here means a real defect:

- `testScanningModifiesNothingOnDisk` failing means a source opened a file for writing, or triggered an access-time update through an API that writes. Find it and use `ContextFile` helpers instead.
- `testDiagnosticsExportContainsNoLedgerContent` failing means the exporter gained a field that leaks. Remove the field.

Never relax an assertion in this file. It encodes a promise printed on the public website.

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 3 tests.

- [ ] **Step 5: Commit**

```bash
git add NativeApp/QuotaBarTests/Context/ContextSafetyTests.swift
git commit -m "test: guard the read-only and no-leak promises for the ledger"
```

---

### Task 6: Opt-in session evidence

**Files:**
- Create: `NativeApp/QuotaBar/Context/SessionEvidence.swift`
- Modify: `NativeApp/QuotaBar/Persistence/SettingsStore.swift` (add key and property)
- Test: `NativeApp/QuotaBarTests/Context/SessionEvidenceTests.swift`

**Interfaces:**
- Consumes: Task 1's `MeasuredStartup`.
- Produces: `actor SessionEvidence`, `SessionEvidence.Summary`, `SessionEvidence.scan(projectsRoot:since:)`, `SettingsStore.sessionEvidenceEnabled`.

Retains three things and nothing else: tool-use names, their timestamps, and assistant `usage` totals. Message text never leaves the parse loop.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import QuotaBar

final class SessionEvidenceTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("quotabar-evidence-\(UUID().uuidString)")
        let session = root.appendingPathComponent("-Users-someone-demo")
        try FileManager.default.createDirectory(
            at: session, withIntermediateDirectories: true)

        // Two assistant turns: the first carries the startup cost.
        let lines = [
            #"{"type":"assistant","timestamp":"2026-08-01T09:00:00.000Z","message":{"usage":{"input_tokens":2,"cache_creation_input_tokens":41715,"cache_read_input_tokens":29037},"content":[{"type":"tool_use","name":"mcp__drawio__open"}]}}"#,
            #"{"type":"assistant","timestamp":"2026-08-01T09:05:00.000Z","message":{"usage":{"input_tokens":9,"cache_creation_input_tokens":0,"cache_read_input_tokens":70752},"content":[{"type":"tool_use","name":"Bash"},{"type":"tool_use","name":"mcp__drawio__save"}]}}"#,
            "not json at all",
        ].joined(separator: "\n")
        try lines.write(to: session.appendingPathComponent("a.jsonl"),
                        atomically: true, encoding: .utf8)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    func testMeasuresStartupFromTheFirstTurn() async {
        let summary = await SessionEvidence().scan(projectsRoot: root, since: nil)
        XCTAssertEqual(summary.measured?.tokens, 70_752) // 41,715 + 29,037
    }

    /// MCP tools are namespaced `mcp__<server>__<tool>`, so a server's usage
    /// is exact rather than inferred.
    func testAttributesToolCallsToTheirMCPServer() async {
        let summary = await SessionEvidence().scan(projectsRoot: root, since: nil)
        XCTAssertEqual(summary.callCounts["mcp:drawio"], 2)
        XCTAssertEqual(summary.callCounts["Bash"], 1)
    }

    func testRecordsLastUsed() async {
        let summary = await SessionEvidence().scan(projectsRoot: root, since: nil)
        XCTAssertEqual(summary.lastUsed["mcp:drawio"],
                       ISO8601.date(from: "2026-08-01T09:05:00.000Z"))
    }

    /// A corrupt line must not abort the scan.
    func testSkipsUnparseableLines() async {
        let summary = await SessionEvidence().scan(projectsRoot: root, since: nil)
        XCTAssertEqual(summary.linesSkipped, 1)
        XCTAssertFalse(summary.callCounts.isEmpty)
    }

    /// 828 MB must not be re-read every refresh.
    func testResumesFromTheStoredOffset() async throws {
        let evidence = SessionEvidence()
        let first = await evidence.scan(projectsRoot: root, since: nil)
        let second = await evidence.scan(projectsRoot: root, since: nil)
        XCTAssertGreaterThan(first.bytesRead, 0)
        XCTAssertEqual(second.bytesRead, 0, "nothing new to read")
    }

    func testMissingRootIsNotAnError() async {
        let absent = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")
        let summary = await SessionEvidence().scan(projectsRoot: absent, since: nil)
        XCTAssertNil(summary.measured)
        XCTAssertTrue(summary.callCounts.isEmpty)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/SessionEvidenceTests CODE_SIGNING_ALLOWED=NO`

Expected: build failure — `cannot find 'SessionEvidence' in scope`.

- [ ] **Step 3: Write minimal implementation**

`NativeApp/QuotaBar/Context/SessionEvidence.swift`:

```swift
import Foundation

/// Reads Claude Code transcripts to learn two things the filesystem cannot
/// tell us: what a session actually cost, and which tools are going unused.
///
/// Off unless the user turns it on. Three fields are extracted — tool-use
/// names, their timestamps, and assistant `usage` totals — and only aggregates
/// are kept. Message text never leaves the parse loop, and none of this is
/// ever written to a diagnostics export.
actor SessionEvidence {

    struct Summary: Equatable, Sendable {
        /// Keyed by `mcp:<server>` for MCP tools, bare tool name otherwise.
        var callCounts: [String: Int] = [:]
        var lastUsed: [String: Date] = [:]
        var measured: MeasuredStartup?
        var linesSkipped = 0
        var bytesRead = 0
    }

    /// Byte offset already consumed per file, so each pass reads only what is
    /// new. Without this the scan would re-read hundreds of megabytes.
    private var offsets: [String: Int] = [:]

    func scan(projectsRoot: URL, since: Date?) -> Summary {
        var summary = Summary()
        guard let walker = FileManager.default.enumerator(
            at: projectsRoot, includingPropertiesForKeys: nil) else { return summary }

        for case let url as URL in walker where url.pathExtension == "jsonl" {
            read(url, into: &summary, since: since)
        }
        return summary
    }

    private func read(_ url: URL, into summary: inout Summary, since: Date?) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let consumed = offsets[url.path] ?? 0
        let bytes = text.utf8.count
        guard bytes > consumed else { return }

        // Whole-file read then skip: transcripts are append-only, and a line
        // count is a safer resume point than a byte index into UTF-8.
        summary.bytesRead += bytes - consumed
        offsets[url.path] = bytes

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = line.data(using: .utf8),
                  let record = try? JSONSerialization.jsonObject(with: data)
                    as? [String: Any]
            else {
                summary.linesSkipped += 1
                continue
            }
            absorb(record, into: &summary, since: since)
        }
    }

    private func absorb(_ record: [String: Any],
                        into summary: inout Summary,
                        since: Date?) {
        let stamp = (record["timestamp"] as? String).flatMap(ISO8601.date(from:))
        if let since, let stamp, stamp < since { return }

        guard let message = record["message"] as? [String: Any] else { return }

        if let usage = message["usage"] as? [String: Any], summary.measured == nil {
            let creation = usage["cache_creation_input_tokens"] as? Int ?? 0
            let read = usage["cache_read_input_tokens"] as? Int ?? 0
            let total = creation + read
            if total > 0 {
                summary.measured = MeasuredStartup(
                    cli: .claude, tokens: total, at: stamp ?? Date())
            }
        }

        guard let blocks = message["content"] as? [[String: Any]] else { return }
        for block in blocks where block["type"] as? String == "tool_use" {
            guard let name = block["name"] as? String else { continue }
            let key = Self.attribution(for: name)
            summary.callCounts[key, default: 0] += 1
            if let stamp, stamp > (summary.lastUsed[key] ?? .distantPast) {
                summary.lastUsed[key] = stamp
            }
        }
    }

    /// `mcp__drawio__open` belongs to the `drawio` server; everything else
    /// stands for itself.
    static func attribution(for toolName: String) -> String {
        guard toolName.hasPrefix("mcp__") else { return toolName }
        let parts = toolName.dropFirst(5).components(separatedBy: "__")
        guard let server = parts.first, !server.isEmpty else { return toolName }
        return "mcp:\(server)"
    }
}
```

Add to `SettingsStore.Key`:

```swift
        static let sessionEvidenceEnabled = "sessionEvidenceEnabled"
```

Add to `SettingsStore`:

```swift
    /// Off by default. Reading transcripts means opening files that contain
    /// everything the user has typed, so this is theirs to turn on knowingly.
    var sessionEvidenceEnabled: Bool {
        get { defaults.bool(forKey: Key.sessionEvidenceEnabled) }
        set { defaults.set(newValue, forKey: Key.sessionEvidenceEnabled) }
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 6 tests.

- [ ] **Step 5: Commit**

```bash
git add NativeApp/QuotaBar/Context/SessionEvidence.swift \
        NativeApp/QuotaBar/Persistence/SettingsStore.swift \
        NativeApp/QuotaBarTests/Context/SessionEvidenceTests.swift
git commit -m "feat: opt-in session evidence for measured cost and unused tools"
```

---

### Task 7: Context presentation

**Files:**
- Create: `NativeApp/QuotaBar/Features/Context/ContextPresentation.swift`
- Test: `NativeApp/QuotaBarTests/Features/ContextPresentationTests.swift`

**Interfaces:**
- Consumes: Task 1's `ContextLedger`, Task 6's `SessionEvidence.Summary`.
- Produces: `ContextPresentation(ledger:evidence:now:)`, its `headline`, `subhead`, `rows`, `unusedServers`, `advisorLine`.

Pure and `Equatable`, exactly like `MenuBarPresentation`, so every sentence is testable without a running app.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import QuotaBar

final class ContextPresentationTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_747_600)

    private func ledger(measured: MeasuredStartup?) -> ContextLedger {
        ContextLedger(items: [
            ContextItem(cli: .claude, kind: .instructions, name: "CLAUDE.md",
                        detail: "", path: URL(fileURLWithPath: "/c"),
                        alwaysTokens: 3_337, onInvokeTokens: 0,
                        enabled: true, scope: .global),
            ContextItem(cli: .claude, kind: .mcpServer, name: "drawio",
                        detail: "", path: URL(fileURLWithPath: "/m"),
                        alwaysTokens: 0, onInvokeTokens: 0,
                        enabled: true, scope: .global, costUnmeasurable: true),
            ContextItem(cli: .claude, kind: .mcpServer, name: "stale",
                        detail: "", path: URL(fileURLWithPath: "/m"),
                        alwaysTokens: 0, onInvokeTokens: 0,
                        enabled: true, scope: .global, costUnmeasurable: true),
        ], scope: .global, measured: measured)
    }

    /// Measured figures carry no tilde. Estimated ones do. The distinction is
    /// the product's whole credibility.
    func testMeasuredHeadlineIsNotMarkedApproximate() {
        let p = ContextPresentation(
            ledger: ledger(measured: MeasuredStartup(cli: .claude, tokens: 70_752,
                                                     at: now)),
            evidence: nil, now: now)
        XCTAssertEqual(p.headline, "70.7k tokens last session")
        XCTAssertFalse(p.headline.contains("~"))
    }

    func testEstimatedHeadlineIsMarkedApproximate() {
        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: nil, now: now)
        XCTAssertEqual(p.headline, "~3.3k tokens before you type")
        XCTAssertTrue(p.headline.hasPrefix("~"))
    }

    /// An MCP server's cost is unknown, and saying so is the honest option.
    func testUnmeasurableItemsSaySoRatherThanShowingZero() throws {
        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: nil, now: now)
        let row = try XCTUnwrap(p.rows.first { $0.name == "drawio" })
        XCTAssertEqual(row.costText, "not measurable")
    }

    func testFlagsServersUnusedInThirtyDays() async {
        var evidence = SessionEvidence.Summary()
        evidence.lastUsed["mcp:drawio"] = now.addingTimeInterval(-3 * 86_400)
        evidence.lastUsed["mcp:stale"] = now.addingTimeInterval(-40 * 86_400)

        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: evidence, now: now)
        XCTAssertEqual(p.unusedServers.map(\.name), ["stale"])
    }

    /// Without evidence, nothing may be called unused — absence of a record is
    /// not evidence of absence of use.
    func testWithoutEvidenceNothingIsCalledUnused() {
        let p = ContextPresentation(ledger: ledger(measured: nil),
                                    evidence: nil, now: now)
        XCTAssertTrue(p.unusedServers.isEmpty)
        XCTAssertNil(p.advisorLine)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/ContextPresentationTests CODE_SIGNING_ALLOWED=NO`

Expected: build failure — `cannot find 'ContextPresentation' in scope`.

- [ ] **Step 3: Write minimal implementation**

```swift
import Foundation

/// Everything the context pages show, derived once and rendered verbatim.
struct ContextPresentation: Equatable {

    struct Row: Equatable, Identifiable {
        let item: ContextItem
        /// "~834 tok", or "not measurable" when the cost genuinely is not.
        let costText: String
        /// "3d ago", or nil when evidence is off.
        let lastUsedText: String?

        var id: String { item.id }
        var name: String { item.name }
    }

    static let unusedAfter: TimeInterval = 30 * 86_400

    let headline: String
    let subhead: String
    let rows: [Row]
    let unusedServers: [ContextItem]
    /// Nil until evidence gives something worth saying.
    let advisorLine: String?

    init(ledger: ContextLedger, evidence: SessionEvidence.Summary?, now: Date) {
        if let measured = ledger.measured {
            headline = "\(Self.compact(measured.tokens)) tokens last session"
            subhead = "Measured by \(measured.cli.displayName), not estimated"
        } else {
            headline = "~\(Self.compact(ledger.alwaysTokens)) tokens before you type"
            subhead = "Estimated from file sizes · \(Self.compact(ledger.onInvokeTokens)) more only if invoked"
        }

        rows = ledger.items.map { item in
            Row(item: item,
                costText: item.costUnmeasurable
                    ? "not measurable"
                    : "~\(Self.compact(item.alwaysTokens)) tok",
                lastUsedText: evidence.flatMap { summary in
                    summary.lastUsed[Self.key(for: item)].map {
                        Self.age(from: $0, to: now)
                    }
                })
        }

        // Absence of a usage record is not evidence of disuse, so with the
        // scanner off nothing is ever accused of being unused.
        if let evidence {
            unusedServers = ledger.items(kind: .mcpServer).filter { item in
                let last = evidence.lastUsed[Self.key(for: item)]
                return last == nil || now.timeIntervalSince(last!) > Self.unusedAfter
            }
        } else {
            unusedServers = []
        }

        advisorLine = unusedServers.isEmpty
            ? nil
            : "\(unusedServers.count) MCP servers unused in 30 days"
    }

    private static func key(for item: ContextItem) -> String {
        item.kind == .mcpServer ? "mcp:\(item.name)" : item.name
    }

    /// "70.7k", "3.3k", "834".
    static func compact(_ tokens: Int) -> String {
        guard tokens >= 1_000 else { return "\(tokens)" }
        let thousands = Double(tokens) / 1_000
        return String(format: "%.1fk", thousands)
    }

    static func age(from date: Date, to now: Date) -> String {
        let days = Int(now.timeIntervalSince(date) / 86_400)
        if days >= 1 { return "\(days)d ago" }
        let hours = Int(now.timeIntervalSince(date) / 3_600)
        return hours >= 1 ? "\(hours)h ago" : "just now"
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 5 tests.

- [ ] **Step 5: Commit**

```bash
git add NativeApp/QuotaBar/Features/Context NativeApp/QuotaBarTests/Features/ContextPresentationTests.swift
git commit -m "feat: context presentation with measured and estimated wording"
```

---

### Task 8: Overview and list pages

**Files:**
- Create: `NativeApp/QuotaBar/Features/Context/ContextOverviewView.swift`
- Create: `NativeApp/QuotaBar/Features/Context/ContextListView.swift`
- Modify: `NativeApp/QuotaBar/Features/Dashboard/DashboardView.swift:13-18` (add `Selection` cases) and `:96-131` (rail buttons, `detailContent`)
- Test: `NativeApp/QuotaBarTests/Features/ContextViewTests.swift`

**Interfaces:**
- Consumes: Task 7's `ContextPresentation`.
- Produces: `ContextOverviewView(presentation:)`, `ContextListView(presentation:kind:title:)`.

Follow the existing card idiom in `ProviderDetailView`: `Palette.card` background, `Palette.line` borders, `Palette.subdued` for secondary text.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
import SwiftUI
@testable import QuotaBar

@MainActor
final class ContextViewTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_747_600)

    private var presentation: ContextPresentation {
        ContextPresentation(
            ledger: ContextLedger(items: [
                ContextItem(cli: .claude, kind: .skill, name: "alpha",
                            detail: "Does the alpha thing.",
                            path: URL(fileURLWithPath: "/a"),
                            alwaysTokens: 40, onInvokeTokens: 900,
                            enabled: true, scope: .global),
                ContextItem(cli: .codex, kind: .mcpServer, name: "supabase",
                            detail: "", path: URL(fileURLWithPath: "/b"),
                            alwaysTokens: 0, onInvokeTokens: 0,
                            enabled: true, scope: .global, costUnmeasurable: true),
            ], scope: .global, measured: nil),
            evidence: nil, now: now)
    }

    /// Renders offscreen: proves the views lay out with real data and no
    /// running app, the same check the README snapshot uses.
    func testOverviewRenders() {
        let renderer = ImageRenderer(content:
            ContextOverviewView(presentation: presentation)
                .environment(\.colorScheme, .dark).frame(width: 700))
        XCTAssertNotNil(renderer.cgImage)
    }

    func testListFiltersToOneKind() {
        let filtered = presentation.rows.filter { $0.item.kind == .mcpServer }
        XCTAssertEqual(filtered.map(\.name), ["supabase"])

        let renderer = ImageRenderer(content:
            ContextListView(presentation: presentation, kind: .mcpServer,
                            title: "MCP servers")
                .environment(\.colorScheme, .dark).frame(width: 700, height: 400))
        XCTAssertNotNil(renderer.cgImage)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/ContextViewTests CODE_SIGNING_ALLOWED=NO`

Expected: build failure — `cannot find 'ContextOverviewView' in scope`.

- [ ] **Step 3: Write minimal implementation**

`ContextOverviewView.swift`:

```swift
import SwiftUI

/// The headline answer: what your setup costs before you type.
struct ContextOverviewView: View {
    let presentation: ContextPresentation

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(presentation.headline)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(Palette.foreground.color)
                    Text(presentation.subhead)
                        .font(.callout)
                        .foregroundStyle(Palette.subdued.color)
                }

                if let advice = presentation.advisorLine {
                    Text(advice)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Palette.watch.color)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.card.color)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Text("Largest always-loaded items")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.foreground.color)

                ForEach(topRows) { row in
                    ContextRowView(row: row)
                }
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }

    private var topRows: [ContextPresentation.Row] {
        presentation.rows
            .filter { !$0.item.costUnmeasurable }
            .sorted { $0.item.alwaysTokens > $1.item.alwaysTokens }
            .prefix(5)
            .map { $0 }
    }
}

/// One line in any context list. Shared so every page reads identically.
struct ContextRowView: View {
    let row: ContextPresentation.Row

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProviderMark(provider: row.item.cli, size: 18, isSelected: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Palette.foreground.color)
                if !row.item.detail.isEmpty {
                    Text(row.item.detail)
                        .font(.caption)
                        .foregroundStyle(Palette.subdued.color)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(row.costText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.foreground.color)
                if let last = row.lastUsedText {
                    Text(last)
                        .font(.caption2)
                        .foregroundStyle(Palette.subdued.color)
                }
            }
        }
        .padding(12)
        .background(Palette.card.color)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
```

`ContextListView.swift`:

```swift
import SwiftUI

/// Every item of one kind, filterable by CLI.
struct ContextListView: View {
    let presentation: ContextPresentation
    let kind: ContextKind
    let title: String

    @State private var cli: ProviderID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(title)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Palette.foreground.color)

                HStack(spacing: 8) {
                    chip(nil, label: "All")
                    ForEach(ProviderID.allCases, id: \.self) { id in
                        chip(id, label: id.displayName)
                    }
                }

                if rows.isEmpty {
                    Text("Nothing of this kind is configured.")
                        .font(.callout)
                        .foregroundStyle(Palette.subdued.color)
                        .padding(.top, 8)
                } else {
                    ForEach(rows) { ContextRowView(row: $0) }
                }
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity)
        .background(Palette.background.color)
    }

    private var rows: [ContextPresentation.Row] {
        presentation.rows
            .filter { $0.item.kind == kind }
            .filter { cli == nil || $0.item.cli == cli }
            .sorted { $0.name < $1.name }
    }

    private func chip(_ id: ProviderID?, label: String) -> some View {
        let selected = cli == id
        return Button { cli = id } label: {
            Text(label)
                .font(.caption.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected
                                 ? Palette.background.color
                                 : Palette.subdued.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? Palette.accent.color : Palette.card.color)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
```

In `DashboardView.swift`, extend `Selection` and add rail entries plus `detailContent` cases:

```swift
    private enum Selection: Hashable {
        case provider(ProviderID)
        case report
        case context
        case contextList(ContextKind)
    }
```

Add to `detailContent`'s switch:

```swift
        case .context:
            ContextOverviewView(presentation: context)
        case .contextList(let kind):
            ContextListView(presentation: context, kind: kind,
                            title: Self.title(for: kind))
```

Add the property and a title helper to `DashboardView`:

```swift
    let context: ContextPresentation

    static func title(for kind: ContextKind) -> String {
        switch kind {
        case .skill: "Skills"
        case .pluginSkill: "Plugins"
        case .mcpServer: "MCP servers"
        case .instructions: "Instructions"
        default: "Context"
        }
    }
```

Add a rail group beneath the existing `reportButton`, following its shape:

```swift
    private var contextGroup: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
                .background(Palette.line.color)
                .padding(.vertical, 10)
                .padding(.horizontal, 10)

            contextButton(.context, label: "Context")
            contextButton(.contextList(.skill), label: "Skills")
            contextButton(.contextList(.pluginSkill), label: "Plugins")
            contextButton(.contextList(.mcpServer), label: "MCP servers")
            contextButton(.contextList(.instructions), label: "Instructions")
        }
    }

    private func contextButton(_ target: Selection, label: String) -> some View {
        let isSelected = selection == target
        return Button { selection = target } label: {
            HStack(spacing: 10) {
                Text(label)
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(Palette.foreground.color)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(isSelected ? Palette.accent.color.opacity(0.2) : Color.clear)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(isSelected ? Palette.accent.color : Color.clear)
                    .frame(width: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
```

Insert `contextGroup` into `rail`'s `VStack` immediately after `reportButton`, before the trailing `Spacer()`.

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 2 tests.

- [ ] **Step 5: Commit**

```bash
git add NativeApp/QuotaBar/Features NativeApp/QuotaBarTests/Features
git commit -m "feat: context overview and per-kind list pages"
```

---

### Task 9: Instructions viewer

**Files:**
- Create: `NativeApp/QuotaBar/Features/Context/InstructionsView.swift`
- Test: `NativeApp/QuotaBarTests/Features/InstructionsViewTests.swift`

**Interfaces:**
- Consumes: Task 7's `ContextPresentation`.
- Produces: `InstructionsView(presentation:read:)` where `read: (URL) -> String?` is injected so tests never touch a real file.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
import SwiftUI
@testable import QuotaBar

@MainActor
final class InstructionsViewTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_785_747_600)

    private var presentation: ContextPresentation {
        ContextPresentation(
            ledger: ContextLedger(items: [
                ContextItem(cli: .claude, kind: .instructions, name: "CLAUDE.md",
                            detail: "", path: URL(fileURLWithPath: "/g/CLAUDE.md"),
                            alwaysTokens: 3_337, onInvokeTokens: 0,
                            enabled: true, scope: .global),
                ContextItem(cli: .codex, kind: .instructions, name: "AGENTS.md",
                            detail: "", path: URL(fileURLWithPath: "/g/AGENTS.md"),
                            alwaysTokens: 2_067, onInvokeTokens: 0,
                            enabled: true, scope: .global),
            ], scope: .global, measured: nil),
            evidence: nil, now: now)
    }

    func testRendersWithInjectedContent() {
        let view = InstructionsView(presentation: presentation) { url in
            "# \(url.lastPathComponent)\n\nSome instructions."
        }
        let renderer = ImageRenderer(content:
            view.environment(\.colorScheme, .dark).frame(width: 760, height: 500))
        XCTAssertNotNil(renderer.cgImage)
    }

    /// An unreadable file must show a reason, not an empty pane.
    func testRendersWhenAFileCannotBeRead() {
        let view = InstructionsView(presentation: presentation) { _ in nil }
        let renderer = ImageRenderer(content:
            view.environment(\.colorScheme, .dark).frame(width: 760, height: 500))
        XCTAssertNotNil(renderer.cgImage)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/InstructionsViewTests CODE_SIGNING_ALLOWED=NO`

Expected: build failure — `cannot find 'InstructionsView' in scope`.

- [ ] **Step 3: Write minimal implementation**

```swift
import SwiftUI

/// Reads the instruction files that load in full on every request.
///
/// `read` is injected so tests render without touching a real file, and so the
/// view itself has no filesystem access of its own.
struct InstructionsView: View {
    let presentation: ContextPresentation
    var read: (URL) -> String? = { try? String(contentsOf: $0, encoding: .utf8) }

    @State private var selected: String?

    private var files: [ContextPresentation.Row] {
        presentation.rows
            .filter { $0.item.kind == .instructions }
            .sorted { $0.item.alwaysTokens > $1.item.alwaysTokens }
    }

    private var current: ContextPresentation.Row? {
        files.first { $0.id == selected } ?? files.first
    }

    var body: some View {
        HStack(spacing: 0) {
            list
            Divider().background(Palette.line.color)
            reader
        }
        .background(Palette.background.color)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Instructions")
                .font(.headline)
                .foregroundStyle(Palette.foreground.color)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

            ForEach(files) { row in
                Button { selected = row.id } label: {
                    HStack(spacing: 8) {
                        ProviderMark(provider: row.item.cli, size: 16,
                                     isSelected: true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.name)
                                .font(.callout)
                                .foregroundStyle(Palette.foreground.color)
                            Text(row.costText)
                                .font(.caption2)
                                .foregroundStyle(Palette.subdued.color)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(row.id == current?.id
                                ? Palette.accent.color.opacity(0.18)
                                : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .frame(width: 230)
        .background(Palette.railBackground.color)
    }

    @ViewBuilder
    private var reader: some View {
        if let current {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(current.item.path.path)
                        .font(.caption)
                        .foregroundStyle(Palette.subdued.color)
                        .textSelection(.enabled)

                    if let body = read(current.item.path) {
                        Text(body)
                            .font(.system(.body, design: .monospaced))
                            .foregroundStyle(Palette.foreground.color)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("This file could not be read.")
                            .font(.callout)
                            .foregroundStyle(Palette.subdued.color)
                    }
                }
                .padding(22)
            }
            .frame(maxWidth: .infinity)
        } else {
            VStack {
                Spacer()
                Text("No instruction files found.")
                    .foregroundStyle(Palette.subdued.color)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }
}
```

Wire it into `DashboardView.detailContent` under `case .contextList(.instructions)` by returning `InstructionsView(presentation: context)` instead of `ContextListView`.

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 2 tests.

- [ ] **Step 5: Commit**

```bash
git add NativeApp/QuotaBar/Features/Context/InstructionsView.swift \
        NativeApp/QuotaBarTests/Features/InstructionsViewTests.swift
git commit -m "feat: read-only viewer for CLAUDE.md and friends"
```

---

### Task 10: Wire into the app and add the evidence toggle

**Files:**
- Modify: `NativeApp/QuotaBar/App/AppEnvironment.swift:10-20` (add `contextEngine`, `evidence`, `@Published var context`)
- Modify: `NativeApp/QuotaBar/Features/Settings/SettingsView.swift` (add the toggle beside the existing `Toggle("Open at login", …)` at line 79)
- Test: `NativeApp/QuotaBarTests/Features/ContextWiringTests.swift`

**Interfaces:**
- Consumes: Tasks 4, 6, 7.
- Produces: `AppEnvironment.context: ContextPresentation`, `AppEnvironment.refreshContext()`.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import QuotaBar

@MainActor
final class ContextWiringTests: XCTestCase {

    private func store() -> SettingsStore {
        let suite = UserDefaults(suiteName: "quotabar.context.\(UUID().uuidString)")!
        return SettingsStore(defaults: suite)
    }

    func testEvidenceIsOffByDefault() {
        XCTAssertFalse(store().sessionEvidenceEnabled)
    }

    func testEvidenceTogglePersists() {
        let settings = store()
        settings.sessionEvidenceEnabled = true
        XCTAssertTrue(settings.sessionEvidenceEnabled)
    }

    /// With evidence off, no transcript is opened and nothing is accused of
    /// being unused.
    func testContextRefreshWithEvidenceOffNamesNothingUnused() async throws {
        let home = try ContextHomeFixture.make()
        defer { ContextHomeFixture.remove(home) }

        let settings = store()
        let ledger = ContextEngine().ledger(home: home, project: nil, measured: nil)
        let presentation = ContextPresentation(
            ledger: ledger,
            evidence: settings.sessionEvidenceEnabled ? SessionEvidence.Summary() : nil,
            now: Date())

        XCTAssertTrue(presentation.unusedServers.isEmpty)
        XCTAssertTrue(presentation.headline.hasPrefix("~"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/ContextWiringTests CODE_SIGNING_ALLOWED=NO`

Expected: PASS for the first two, failure or compile error until `AppEnvironment` exposes context. Confirm all three pass only after Step 3.

- [ ] **Step 3: Write minimal implementation**

Add to `AppEnvironment`:

```swift
    let contextEngine = ContextEngine()
    let evidence = SessionEvidence()

    @Published private(set) var context = ContextPresentation(
        ledger: ContextLedger(items: [], scope: .global, measured: nil),
        evidence: nil, now: Date())

    /// Rebuilds the ledger. Scanning is filesystem work, so it happens off the
    /// main actor and only the finished presentation comes back.
    func refreshContext() async {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let wantsEvidence = settings.sessionEvidenceEnabled

        let summary: SessionEvidence.Summary? = wantsEvidence
            ? await evidence.scan(
                projectsRoot: home.appendingPathComponent(".claude/projects"),
                since: Date().addingTimeInterval(-SessionEvidence.lookback))
            : nil

        let engine = contextEngine
        let ledger = await Task.detached(priority: .utility) {
            engine.ledger(home: home, project: nil, measured: summary?.measured)
        }.value

        context = ContextPresentation(ledger: ledger, evidence: summary, now: Date())
    }
```

Add to `SessionEvidence`:

```swift
    /// Far enough back to judge a 30-day unused window with margin.
    static let lookback: TimeInterval = 45 * 86_400
```

Call `await refreshContext()` at the end of `AppEnvironment.start()`.

In the settings form, add the toggle with its reason stated at the control:

```swift
    Toggle("Detect unused skills and MCP servers", isOn: $evidenceEnabled)
    Text("""
        Reads your Claude Code session logs to see which tools you actually \
        call. Only tool names, timestamps and token totals are read — never \
        message text — and nothing is included in a support export.
        """)
        .font(.caption)
        .foregroundStyle(Palette.subdued.color)
```

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 3 tests. Then run the whole suite:

`xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO`

Expected: all green, no regressions.

- [ ] **Step 5: Commit**

```bash
git add NativeApp/QuotaBar NativeApp/QuotaBarTests
git commit -m "feat: wire the context ledger into the app with an opt-in scanner"
```

---

### Task 11: Trust, privacy and product documentation

**Files:**
- Modify: `docs/privacy.md`, `docs/trust.md`, `README.md`, `website/index.html`
- Test: `NativeApp/QuotaBarTests/Context/DocumentationTests.swift`

**Interfaces:**
- Consumes: everything above.
- Produces: no code. The trust documents ship with the behaviour, not after it.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import QuotaBar

/// The privacy page is part of the product. A scanner that ships before its
/// disclosure is a broken promise, so the disclosure is testable.
final class DocumentationTests: XCTestCase {

    private func repoFile(_ name: String, file: StaticString = #filePath) throws -> String {
        // .../NativeApp/QuotaBarTests/Context/<this file>
        let root = URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent()   // Context
            .deletingLastPathComponent()   // QuotaBarTests
            .deletingLastPathComponent()   // NativeApp
            .deletingLastPathComponent()   // repo root
        return try String(contentsOf: root.appendingPathComponent(name),
                          encoding: .utf8)
    }

    func testPrivacyPageDocumentsEveryPathTheLedgerReads() throws {
        let privacy = try repoFile("docs/privacy.md")
        for path in ["~/.claude", "~/.codex", "~/.gemini", "~/.grok",
                     "~/.claude/projects"] {
            XCTAssertTrue(privacy.contains(path),
                          "privacy.md does not mention \(path)")
        }
    }

    func testPrivacyPageStatesTheScannerIsOptIn() throws {
        let privacy = try repoFile("docs/privacy.md").lowercased()
        XCTAssertTrue(privacy.contains("opt-in") || privacy.contains("off by default"))
    }

    func testTrustPageOffersAVerificationCommand() throws {
        let trust = try repoFile("docs/trust.md")
        XCTAssertTrue(trust.contains("Context Ledger"),
                      "trust.md has no section for the ledger")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar -destination 'platform=macOS' -only-testing:QuotaBarTests/DocumentationTests CODE_SIGNING_ALLOWED=NO`

Expected: FAIL — `privacy.md does not mention ~/.codex`.

- [ ] **Step 3: Write the documentation**

In `docs/privacy.md`, add a section listing every path from Task 2 and 3's table, what is extracted from each, and that nothing is written. State that the transcript scanner is **off by default**, that it extracts only tool names, timestamps and `usage` totals, and that message text is never retained.

In `docs/trust.md`, add a **Context Ledger** section with a command the reader can run themselves:

````markdown
## Context Ledger

It reads configuration and never writes it. Watch for yourself — open the
Context page, then check nothing changed:

```bash
find ~/.claude ~/.codex ~/.gemini ~/.grok -newermt '-5 minutes' 2>/dev/null
```

Empty output means nothing under those directories was modified.
````

In `README.md`, add the Context Ledger to **What it does**, in the existing voice. In `website/index.html`, add a claim to the `claims` list stating that the ledger makes no network request and writes nothing.

- [ ] **Step 4: Run test to verify it passes**

Run the same command as Step 2. Expected: PASS, 3 tests.

- [ ] **Step 5: Commit**

```bash
git add docs README.md website/index.html NativeApp/QuotaBarTests/Context/DocumentationTests.swift
git commit -m "docs: disclose what the context ledger reads"
```

---

## Verification

After Task 11, from `NativeApp/`:

```bash
xcodegen generate
xcodebuild test -project QuotaBar.xcodeproj -scheme QuotaBar \
  -destination 'platform=macOS' -only-testing:QuotaBarTests CODE_SIGNING_ALLOWED=NO
```

Then, by hand:

1. Launch, open the dashboard, click **Context**. The headline reads
   `~Nk tokens before you type`, with a tilde.
2. Confirm nothing was written: `find ~/.claude ~/.codex ~/.gemini ~/.grok -newermt '-5 minutes'` prints nothing.
3. Enable the scanner in Settings. The headline switches to a measured figure
   with no tilde, and unused servers are named.
4. Export diagnostics from Settings and read the file. It must contain no path,
   item name or token figure.
5. Open **Instructions** and confirm `CLAUDE.md` renders and scrolls.
