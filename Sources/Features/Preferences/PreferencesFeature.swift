import O2Core
import SwiftUI

/// The settings panes, other than Machines and Notifications.
package enum PreferencesFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.settingsSearch = { AnyView(Results()) }
    app.settings += [
      SettingsPane("general", title: "General", symbol: "gearshape", order: 5) { GeneralPane() },
      SettingsPane("threads", title: "Threads", symbol: "list.bullet", order: 30) { ThreadsPane() },
      SettingsPane("chat", title: "Chat", symbol: "bubble.left.and.bubble.right", order: 40) { ChatPane() },
      SettingsPane("changes", title: "Changes", symbol: "plus.forwardslash.minus", order: 50) { ChangesPane() },
      SettingsPane("projects", title: "Projects", symbol: "folder", order: 60) { ProjectsPane() },
      SettingsPane("source-control", title: "Source Control", symbol: "arrow.triangle.branch", order: 70) { SourceControlPane() },
      SettingsPane("shortcuts", title: "Shortcuts", symbol: "keyboard", order: 80) { ShortcutsPane() },
      SettingsPane("archive", title: "Archive", symbol: "archivebox", order: 90) { ArchivePane() },
      SettingsPane("storage", title: "Storage", symbol: "internaldrive", order: 100) { StoragePane() },
      SettingsPane("diagnostics", title: "Diagnostics", symbol: "stethoscope", order: 110) { DiagnosticsPane() },
    ]
    addStudioSteps(to: &app)
  }
}
