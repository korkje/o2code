import O2Core
import SwiftUI

/// Every settings pane, with the list of them on the left as in T3 Code.
struct SettingsView: View {
  @Environment(AppModel.self) private var model
  private let panes = Extensions.app.settings.sorted { $0.order < $1.order }

  var body: some View {
    @Bindable var model = model
    let chosen = panes.first { $0.id == model.settingsPane } ?? panes.first
    HStack(spacing: 0) {
      if panes.count > 1 {
        List(selection: Binding(get: { chosen?.id }, set: { model.settingsPane = $0 })) {
          ForEach(panes) { Label($0.title, systemImage: $0.symbol).tag($0.id) }
        }
        .listStyle(.sidebar).scrollContentBackground(.hidden).frame(width: 190)
        Divider()
      }
      if let chosen { chosen.view().id(chosen.id).frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
  }
}
