import O2Core
import SwiftUI

/// Every settings pane, with the list of them on the left as in T3 Code. One search above the list covers them all.
struct SettingsView: View {
  @Environment(AppModel.self) private var model
  @FocusState private var searches: Bool
  private static var panes: [SettingsPane] { Extensions.app.settings.sorted { $0.order < $1.order } }

  private static let groups: [(title: String, range: Range<Int>)] = [("", 0..<50), ("Agents", 50..<65), ("Code", 65..<80), ("Connections", 80..<90), ("More", 90..<1000)]
  private func rows(_ panes: [SettingsPane], _ range: Range<Int>) -> some View {
    ForEach(panes.filter { range.contains($0.order) }) { Label($0.title, systemImage: $0.symbol).tag($0.id) }
  }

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
            SearchField("Search Settings", text: $model.settingsQuery, focus: $searches)
              .help("Search settings (/ or ⌘F)")
              .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
              .onExitCommand { if model.settingsQuery.isEmpty { model.leavePage() } else { model.settingsQuery = "" } }
          }
          List(
            selection: Binding(
              get: { isSearching ? nil : chosen?.id },
              set: { if let id = $0 { (model.settingsPane, model.settingsQuery) = (id, "") } })
          ) {
            ForEach(Self.groups, id: \.title) { group in
              if group.title.isEmpty { rows(panes, group.range) } else if panes.contains(where: { group.range.contains($0.order) }) { Section(group.title) { rows(panes, group.range) } }
            }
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
    .onChange(of: model.settingsSearchRequest) { searches = true }
    .onDisappear { model.settingsQuery = "" }
  }
}
