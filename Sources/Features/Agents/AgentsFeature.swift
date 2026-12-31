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
    app.threadBanner { AgentThreadBanners(thread: $0) }
    addStudioSteps(to: &app)
  }
}
