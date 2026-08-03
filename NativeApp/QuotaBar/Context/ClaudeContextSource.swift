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
        switch ContextFile.read(at: url) {
        case .missing:
            return []
        case .unreadable:
            return [unreadable(url, name: url.lastPathComponent, enabled: true, scope: scope)]
        case .text(let text):
            return [ContextItem(
                cli: cli, kind: .instructions, name: url.lastPathComponent,
                detail: "Loaded in full on every request", path: url,
                alwaysTokens: TokenEstimator.tokens(of: text), onInvokeTokens: 0,
                enabled: true, scope: scope)]
        }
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
        switch ContextFile.read(at: file) {
        case .missing:
            return nil
        case .unreadable:
            return unreadable(file, name: name, enabled: enabled, scope: .global)
        case .text(let text):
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
    }

    /// A file that exists but couldn't be decoded — surfaced so a broken
    /// config reads as "could not read this" rather than silently shrinking
    /// the total.
    private func unreadable(_ path: URL, name: String, enabled: Bool, scope: Scope) -> ContextItem {
        ContextItem(
            cli: cli, kind: .unreadable, name: name,
            detail: "Could not read this file — bad encoding or permissions",
            path: path, alwaysTokens: 0, onInvokeTokens: 0,
            enabled: enabled, scope: scope)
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
