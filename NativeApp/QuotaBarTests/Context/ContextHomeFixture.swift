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
