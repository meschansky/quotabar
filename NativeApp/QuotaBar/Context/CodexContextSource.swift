import Foundation

/// Reads `~/.codex`.
struct CodexContextSource: ContextSource {
    let cli = ProviderID.codex

    func scan(home: URL, project: ProjectRef?) -> [ContextItem] {
        let root = home.appendingPathComponent(".codex")
        let config = root.appendingPathComponent("config.toml")

        var items = ContextFile.instructionItem(
            cli: cli, url: root.appendingPathComponent("AGENTS.md"), scope: .global)

        items += ContextFile.mcpServerItems(cli: cli, inTOMLAt: config)

        if let project {
            items += ContextFile.instructionItem(
                cli: cli, url: project.path.appendingPathComponent("AGENTS.md"),
                scope: .project(project.name))
        }
        return items
    }
}
