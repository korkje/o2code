import O2Core
import SwiftUI

/// Every settings pane, with the list of them on the left as in T3 Code. One search above the list covers them all.
struct SettingsView: View {
  @Environment(AppModel.self) private var model
  private static var panes: [SettingsPane] { Extensions.app.settings.sorted { $0.order < $1.order } }

  /// The pane in view. None while a search is on, since its results come from all of them.
  static func pane(_ model: AppModel) -> SettingsPane? {
    guard model.settingsQuery.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    return panes.first { $0.id == model.settingsPane } ?? panes.first
  }

  var body: some View {
    @Bindable var model = model
    let panes = Self.panes
    let chosen = panes.first { $0.id == model.settingsPane } ?? panes.first
    let isSearching = !model.settingsQuery.trimmingCharacters(in: .whitespaces).isEmpty
    HStack(spacing: 0) {
      if panes.count > 1 {
        VStack(spacing: 0) {
          if Extensions.app.settingsSearch != nil {
            SearchField("Search Settings", text: $model.settingsQuery)
              .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
              .onExitCommand { if model.settingsQuery.isEmpty { model.leavePage() } else { model.settingsQuery = "" } }
          }
          List(
            selection: Binding(
              get: { isSearching ? nil : chosen?.id },
              set: { if let id = $0 { (model.settingsPane, model.settingsQuery) = (id, "") } })
          ) {
            ForEach(panes) { Label($0.title, systemImage: $0.symbol).tag($0.id) }
          }
          .listStyle(.sidebar).scrollContentBackground(.hidden)
        }
        .frame(width: 190)
        Divider()
      }
      // The panes lie on the window's own background, all of them the same.
      Group {
        if isSearching, let results = Extensions.app.settingsSearch { results() } else if let chosen { chosen.view().id(chosen.id) }
      }
      .scrollContentBackground(.hidden).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .onDisappear { model.settingsQuery = "" }
  }
}
