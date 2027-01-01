import O2Core
import SwiftUI

/// The settings panes, other than Machines and Notifications.
package enum PreferencesFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    // Every setting, here where the command palette reads them too.
    app.settingsEntries.insert(contentsOf: Search.entries, at: 0)
    app.settingsSearch = { AnyView(Results()) }
    Device.seed()
    app.settings += [
      SettingsPane("general", title: "General", symbol: "gearshape", order: 5) { GeneralPane() },
      SettingsPane("threads", title: "Threads", symbol: "list.bullet", order: 66) { ThreadsPane() },
      SettingsPane("chat", title: "Chat", symbol: "bubble.left.and.bubble.right", order: 30) { ChatPane() },
      SettingsPane("changes", title: "Changes", symbol: "plus.forwardslash.minus", order: 35) { ChangesPane() },
      SettingsPane("projects", title: "Projects", symbol: "folder", order: 70) { ProjectsPane() },
      SettingsPane("source-control", title: "Source Control", symbol: "arrow.triangle.branch", order: 72) { SourceControlPane() },
      SettingsPane("shortcuts", title: "Shortcuts", symbol: "keyboard", order: 40) { ShortcutsPane() },
      SettingsPane("archive", title: "Archive", symbol: "archivebox", order: 95) { ArchivePane() },
      SettingsPane("storage", title: "Storage", symbol: "internaldrive", order: 74) { StoragePane() },
      SettingsPane("diagnostics", title: "Diagnostics", symbol: "stethoscope", order: 90) { DiagnosticsPane() },
    ]
    addStudioSteps(to: &app)
  }
}
