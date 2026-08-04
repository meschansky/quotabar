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

        // Present but not valid UTF-8: a distinct failure mode from a missing
        // frontmatter fence — must also be reported, not skipped.
        try writeBytes(root, ".claude/skills/corrupt/SKILL.md", [0xFF, 0xFE, 0xFD, 0xFC])

        // A project's own CLAUDE.md, undecodable. Project instructions live
        // at `<project>/CLAUDE.md` (no `.claude/` prefix), so this sits at
        // the fixture root — distinct from the global CLAUDE.md above — and
        // is exercised by pointing a ProjectRef's path at this same root.
        try writeBytes(root, "CLAUDE.md", [0xFF, 0xFE, 0xFD, 0xFC])

        try write(root,
                  ".claude/plugins/cache/mkt/plug/1.0.0/skills/beta/SKILL.md", """
            ---
            name: beta
            description: A plugin skill.
            ---

            body
            """)

        // Explicitly disabled by "off@mkt": false in settings.json below.
        try write(root,
                  ".claude/plugins/cache/mkt/off/1.0.0/skills/gamma/SKILL.md", """
            ---
            name: gamma
            description: A disabled plugin skill.
            ---

            body
            """)

        // Not mentioned in settings.json at all: absence must default to
        // enabled, not disabled.
        try write(root,
                  ".claude/plugins/cache/mkt/unlisted/1.0.0/skills/delta/SKILL.md", """
            ---
            name: delta
            description: A plugin skill with no settings entry.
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

        // Present but not valid UTF-8 — a distinct failure mode from a
        // missing extension directory, must also be reported, not skipped.
        try writeBytes(root, ".gemini/extensions/broken/gemini-extension.json",
                       [0xFF, 0xFE, 0xFD, 0xFC])

        try write(root, ".grok/config.toml", """
            [models]
            default = "grok-4.5"

            [mcp_servers.drawio]
            command = "npx"

            [[marketplace.sources]]
            name = "official"
            git = "https://github.com/example/marketplace.git"
            """)
        try write(root, ".grok/installed-plugins/example/plugin.json", """
            {"name": "example"}
            """)

        return root
    }

    /// A minimal home containing a single undecodable file at `path`, plus
    /// nothing else. Isolated from `make()`'s fixture so it can corrupt a
    /// file — such as `.codex/config.toml` — that `make()` needs valid for
    /// its own happy-path tests.
    static func makeWithUnreadableFile(at path: String) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("quotabar-context-\(UUID().uuidString)")
        try writeBytes(root, path, [0xFF, 0xFE, 0xFD, 0xFC])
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

    /// A `String` can't hold invalid UTF-8, so undecodable fixtures are
    /// written as raw bytes. 0xFF and 0xFE never appear in valid UTF-8.
    private static func writeBytes(_ root: URL, _ path: String, _ bytes: [UInt8]) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: url)
    }
}
