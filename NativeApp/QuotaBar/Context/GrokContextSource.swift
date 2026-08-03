import Foundation

/// Reads `~/.grok`. Grok exposes no user instruction file, so none is reported.
struct GrokContextSource: ContextSource {
    let cli = ProviderID.grok

    func scan(home: URL, project: ProjectRef?) -> [ContextItem] {
        let root = home.appendingPathComponent(".grok")
        let config = root.appendingPathComponent("config.toml")

        var items = ContextFile.mcpServerItems(cli: cli, inTOMLAt: config)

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
