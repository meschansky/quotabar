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
