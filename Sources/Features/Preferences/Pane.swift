import O2Core
import SwiftUI

/// Whose settings a row shows: a machine's, or one project's on it.
struct Target {
  let server: Server
  var project: String?
}

/// What every pane has around it: the search, the choice of machine, and what went wrong.
struct Pane<Content: View>: View {
  /// Whether the pane can show all machines at once, one of them, or brings its own.
  enum Reach { case every, one, none }

  @Environment(AppModel.self) private var model
  var reach = Reach.every
  @ViewBuilder let content: ([Server]) -> Content

  private var store: Store { .shared }

  var body: some View {
    @Bindable var store = Store.shared
    VStack(spacing: 0) {
      HStack {
        TextField("Search Settings", text: $store.query).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
        Spacer(minLength: 8)
        if model.servers.count > 1, reach != .none { picker }
      }
      .padding(.horizontal, 20).padding(.vertical, 10)
      if let failure = store.failure { banner(failure) }
      if !store.query.trimmingCharacters(in: .whitespaces).isEmpty {
        Results()
      } else {
        page
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background {
      ForEach(chosen) { server in
        Color.clear.task(id: server.connection.map(ObjectIdentifier.init)) { await Store.shared.follow(server) }
      }
    }
    .onDisappear { Store.shared.failure = nil }
  }

  /// The machines the pane is about.
  private var chosen: [Server] {
    switch reach {
    case .every: model.server(store.scope).map { [$0] } ?? model.servers
    case .one: (model.server(store.scope) ?? model.localServer ?? model.servers.first).map { [$0] } ?? []
    case .none: model.servers
    }
  }

  private var picker: some View {
    Picker("Machine", selection: Binding<Server.ID?>(
      get: { reach == .one ? chosen.first?.id : model.server(store.scope)?.id }, set: { store.scope = $0 })
    ) {
      if reach == .every { Text("All Machines").tag(Server.ID?.none) }
      ForEach(model.servers) { Text($0.name).tag(Optional($0.id)) }
    }
    .fixedSize()
  }

  private func banner(_ message: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
      // No fixed size: the window takes its least height from the panes, and fixed text would wrap to it at no width.
      Label(message, systemImage: "exclamationmark.triangle").textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
      Button("Dismiss") { store.failure = nil }
    }
    .padding(.horizontal, 20).padding(.bottom, 8)
  }

  @ViewBuilder private var page: some View {
    let servers = chosen
    if servers.isEmpty {
      ContentUnavailableView("No Machine Connected", systemImage: "desktopcomputer", description: Text("Connect one under Machines."))
        .frame(maxHeight: .infinity)
    } else if servers.allSatisfy({ $0.settings.object?.isEmpty != false }) {
      if servers.contains(where: { $0.status == .connecting }) {
        ProgressView("Loading settings…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView(
          "Offline", systemImage: "wifi.slash",
          description: Text("Settings show once \(servers.map(\.name).joined(separator: " and ")) is connected. Trying again…"))
        .frame(maxHeight: .infinity)
      }
    } else {
      let offline = servers.filter { $0.status != .online }
      VStack(alignment: .leading, spacing: 0) {
        if !offline.isEmpty {
          Label("Offline: \(offline.map(\.name).joined(separator: ", ")). Its settings stay as they are until it’s back.", systemImage: "wifi.slash")
            .foregroundStyle(.secondary).padding(.horizontal, 20)
        }
        content(servers)
      }
    }
  }
}

/// A grouped form that brings the setting a search asked for into view.
struct Page<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    ScrollViewReader { scroll in
      Form(content: content)
        .formStyle(.grouped).scrollContentBackground(.hidden)
        .task(id: Store.shared.found) {
          guard let found = Store.shared.found else { return }
          try? await Task.sleep(for: .milliseconds(100))
          if let section = Search.sections.first(where: { $0.value.contains(found) })?.key {
            scroll.scrollTo("section " + section, anchor: .top)
            try? await Task.sleep(for: .milliseconds(200))
          }
          scroll.scrollTo(found, anchor: .center)
          Store.shared.found = nil
        }
    }
  }
}

extension View {
  /// Names a section of a form, for the search to go to.
  func jumpSection(_ name: String) -> some View { id("section " + name) }
}
