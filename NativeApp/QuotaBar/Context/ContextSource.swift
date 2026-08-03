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

    /// Distinguishes "nothing here" from "something here QuotaBar can't
    /// read". A plain `String?` collapses both to nil — exactly the silent
    /// drop `ContextKind.unreadable` exists to prevent — so every reader
    /// routes through this instead.
    enum ReadResult: Equatable {
        case missing
        case unreadable
        case text(String)
    }

    static func read(at url: URL) -> ReadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return .unreadable }
        return .text(text)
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

extension ContextFile {

    /// A file that exists but couldn't be decoded — surfaced so a broken
    /// config reads as "could not read this" rather than silently shrinking
    /// the total.
    static func unreadableItem(cli: ProviderID, name: String, path: URL,
                               enabled: Bool = true, scope: Scope = .global) -> ContextItem {
        ContextItem(
            cli: cli, kind: .unreadable, name: name,
            detail: "Could not read this file — bad encoding or permissions",
            path: path, alwaysTokens: 0, onInvokeTokens: 0,
            enabled: enabled, scope: scope)
    }

    /// The shared shape for an instruction file loaded in full. A file that
    /// exists but can't be decoded surfaces as `.unreadable` rather than
    /// vanishing the way a genuinely absent file correctly does.
    static func instructionItem(cli: ProviderID, url: URL, scope: Scope) -> [ContextItem] {
        switch read(at: url) {
        case .missing:
            return []
        case .unreadable:
            return [unreadableItem(cli: cli, name: url.lastPathComponent, path: url, scope: scope)]
        case .text(let text):
            return [ContextItem(
                cli: cli, kind: .instructions, name: url.lastPathComponent,
                detail: "Loaded in full on every request", path: url,
                alwaysTokens: TokenEstimator.tokens(of: text), onInvokeTokens: 0,
                enabled: true, scope: scope)]
        }
    }

    /// The shared shape for a listed-but-uncosted MCP server. A server's
    /// tool schema exists only once it's running, and QuotaBar will not run
    /// other people's commands, so no token figure is ever attached.
    static func mcpItem(cli: ProviderID, name: String, path: URL) -> ContextItem {
        ContextItem(
            cli: cli, kind: .mcpServer, name: name,
            detail: "Tool schemas load on every request",
            path: path, alwaysTokens: 0, onInvokeTokens: 0,
            enabled: true, scope: .global, costUnmeasurable: true)
    }

    /// MCP servers declared as `[mcp_servers.<name>]` tables in a TOML
    /// config (Codex, Grok).
    ///
    /// Deliberately narrow rather than a TOML parser: it matches this one
    /// header shape and ignores everything else, so it cannot mis-read the
    /// parts of the file it has no business reading. A nested table such as
    /// `[mcp_servers.foo.env]` collapses onto its parent `foo` rather than
    /// counting as a second server. A file that exists but can't be decoded
    /// surfaces as one `.unreadable` item rather than silently reporting
    /// zero servers.
    static func mcpServerItems(cli: ProviderID, inTOMLAt url: URL) -> [ContextItem] {
        switch read(at: url) {
        case .missing:
            return []
        case .unreadable:
            return [unreadableItem(cli: cli, name: url.lastPathComponent, path: url)]
        case .text(let text):
            var names: Set<String> = []
            for line in text.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                // An array-of-tables header such as `[[marketplace.sources]]`
                // already fails this prefix check (its 2nd character is `[`,
                // not `m`), so no separate `[[` exclusion is needed.
                guard trimmed.hasPrefix("[mcp_servers."), trimmed.hasSuffix("]")
                else { continue }
                let body = trimmed.dropFirst("[mcp_servers.".count).dropLast()
                if let name = body.split(separator: ".").first, !name.isEmpty {
                    names.insert(String(name))
                }
            }
            return names.sorted().map { mcpItem(cli: cli, name: $0, path: url) }
        }
    }

    /// MCP servers declared under an `mcpServers` key in a JSON config
    /// (Gemini). Same unreadable-surfacing as the TOML variant above.
    static func mcpServerItems(cli: ProviderID, inJSONAt url: URL) -> [ContextItem] {
        switch read(at: url) {
        case .missing:
            return []
        case .unreadable:
            return [unreadableItem(cli: cli, name: url.lastPathComponent, path: url)]
        case .text(let text):
            guard let data = text.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let servers = root["mcpServers"] as? [String: Any]
            else { return [] }
            return servers.keys.sorted().map { mcpItem(cli: cli, name: $0, path: url) }
        }
    }

    /// A directory of `<name>/SKILL.md` items, plus flat `<name>.md` files.
    /// Claude uses both shapes (skills are directories, agents are files);
    /// Gemini uses only the first.
    ///
    /// Shared by every CLI that uses this layout rather than duplicated per
    /// source — two copies of a parser is exactly the drift this codebase
    /// avoids.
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
        switch read(at: file) {
        case .missing:
            return nil
        case .unreadable:
            return unreadableItem(cli: cli, name: name, path: file, enabled: enabled)
        case .text(let text):
            guard let parts = frontmatter(text) else {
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
}
