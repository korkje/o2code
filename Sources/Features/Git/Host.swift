import O2Core
import SwiftUI
import T3Kit

/// What is always there while the app runs: the status of the open thread's folder, the sheets,
/// script shortcuts, and progress when the details card is out of sight.
struct GitHost: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var center = GitCenter.shared
    let place = model.gitPlace
    let connection = model.server(place?.checkout.server)?.connection
    ZStack(alignment: .topTrailing) {
      Color.clear.frame(width: 0, height: 0)
        .sheet(item: $center.sheet) { sheet in
          content(sheet).environment(model)
        }
      Color.clear.frame(width: 0, height: 0).warningAlert($center.warning)
      shortcuts
      if let place, center.rowsShown <= 0 { floating(place) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    .task(id: Followed(place?.checkout, connection)) {
      guard let connection, let place else { return }
      // The server answers with what it last saw, so it is asked to look again.
      center.refresh(at: place, model: model)
      await center.watch.follow(connection, place.checkout)
    }
    .task(id: connection.map(ObjectIdentifier.init)) {
      guard let connection, let server = place?.checkout.server else { return }
      await Scripts.shared.followShortcuts(connection, server: server)
    }
    .task(id: connection.map(ObjectIdentifier.init)) {
      guard let connection, let server = place?.checkout.server else { return }
      await Scripts.shared.loadProjectScripts(connection, server: server)
    }
    // Coming back to the app is when something may have happened elsewhere.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      if let place { center.refresh(at: place, model: model) }
    }
    .onChange(of: place?.checkout) { center.showsBranches = false }
  }

  @ViewBuilder private func content(_ sheet: Sheet) -> some View {
    switch sheet {
    case .commit(let place): CommitSheet(place: place)
    case .publish(let place): PublishSheet(place: place)
    case .branches(let place):
      VStack(spacing: 0) {
        BranchPicker(place: place)
        Divider()
        HStack {
          Spacer()
          Button("Done") { GitCenter.shared.sheet = nil }.keyboardShortcut(.cancelAction)
        }
        .padding(12)
      }
      .frame(width: 440, height: 480)
    case .script(let draft): ScriptEditor(draft: draft)
    case .output(let checkout): OutputSheet(checkout: checkout)
    }
  }

  /// The server's shortcuts for the open project's scripts.
  @ViewBuilder private var shortcuts: some View {
    if let context = Scripts.shared.context(model) {
      ForEach(Scripts.shared.scripts(context)) { script in
        if let shortcut = Scripts.shared.keys(script.id, on: context.server.id)?.shortcut {
          Button(script.name) { Task { await Scripts.shared.run(script, context, model: model) } }
            .keyboardShortcut(shortcut)
            .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
      }
    }
  }

  /// A narrow window has no card, and an action must still be seen.
  @ViewBuilder private func floating(_ place: Place) -> some View {
    let activity = GitCenter.shared.activity(place.checkout)
    if activity.progress != nil || activity.failure != nil || activity.done != nil {
      ActivityStatus(place: place, repo: GitCenter.shared.watch.repo(at: place), activity: activity)
        .padding(6)
        .frame(width: 300)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .padding(16)
    }
  }
}
