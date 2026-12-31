import O2Core
import SwiftUI

/// The agents' settings: providers and accounts, their tools, and the secrets they are given.
package enum AgentsFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.settings += [
      SettingsPane("agents", title: "Agents", symbol: "cpu", order: 60) { AgentsPane() },
      SettingsPane("tools", title: "Tools", symbol: "wrench.and.screwdriver", order: 62) { ToolsPane() },
      SettingsPane("secrets", title: "Secrets", symbol: "key", order: 64) { SecretsPane() },
    ]
    app.settingsEntries += [
      ("agents", "Agents", [
        ("Agents and accounts", "providers claude codex cursor opencode sign in out add"), ("Agent versions", "update install cli"),
        ("Models", "custom hide favorite order"), ("Environment variables", "env secret api key"), ("Usage access", "limits quota"),
      ]),
      ("tools", "Tools", [
        ("MCP servers", "tools connect gateway"), ("Skills", "commands"), ("T3 tool approvals", "permissions allow ask"),
        ("Found in your agents", "import mcp"),
      ]),
      ("secrets", "Secrets", [("Secrets", "passwords keys tokens credentials replace delete"), ("Secret providers", "1password vault")]),
    ].flatMap { pane, section, rows in
      rows.map { SettingsEntry(id: "\(pane) \($0.0)", title: $0.0, pane: pane, section: section, terms: $0.1) }
    }
    app.threadBanner { AgentThreadBanners(thread: $0) }
    app.takeSecret = { SecretTakers.shared.take($0, in: $1) }
    addStudioSteps(to: &app)
  }
}
