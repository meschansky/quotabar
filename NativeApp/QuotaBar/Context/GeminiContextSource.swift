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

        items += ContextFile.mcpServerItems(cli: cli, inJSONAt: settings)

        items += extensions(root.appendingPathComponent("extensions"))

        if let project {
            items += ContextFile.instructionItem(
                cli: cli, url: project.path.appendingPathComponent("GEMINI.md"),
                scope: .project(project.name))
        }
        return items
    }

    /// An extension is a directory holding `gemini-extension.json`. A
    /// manifest that exists but can't be decoded surfaces as `.unreadable`,
    /// same as every other config this source reads — a missing one still
    /// yields nothing.
    private func extensions(_ directory: URL) -> [ContextItem] {
        ContextFile.directories(in: directory).compactMap { entry -> ContextItem? in
            let manifest = entry.appendingPathComponent("gemini-extension.json")
            switch ContextFile.read(at: manifest) {
            case .missing:
                return nil
            case .unreadable:
                return ContextFile.unreadableItem(
                    cli: cli, name: entry.lastPathComponent, path: manifest)
            case .text(let text):
                guard let data = text.data(using: .utf8),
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
}
