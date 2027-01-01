import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The details card's web servers that the thread's terminals and agent started (ThreadServersPanel).
struct ServerRows: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  @State private var found: [LocalServer] = []
  @State private var limit = ServerRows.page
  /// T3 shows four, and as many more at each press.
  static let page = 4
  @State private var stopping: LocalServer.ID?

  private var server: Server? { model.server(thread.serverId) }

  var body: some View {
    // Always there, so it can go on looking.
    VStack(alignment: .leading, spacing: 2) {
      if !found.isEmpty {
        CardHeading("Servers")
        ForEach(found.prefix(limit)) { row($0) }
        if found.count > limit {
          more("Show \(min(Self.page, found.count - limit)) More") { limit += Self.page }
        }
        if limit > Self.page, found.count > Self.page {
          more("Show Less") { limit = Self.page }
        }
      }
    }
    .task(id: server?.connection.map(ObjectIdentifier.init)) {
      guard let connection = server?.connection else { return }
      try? await connection.stream("subscribeDiscoveredLocalServers", [:]) { events in
        guard let event = events.last else { return }
        found = (event["servers"]?.array ?? []).compactMap(LocalServer.init).filter { $0.threadId == thread.id }.sorted { $0.port < $1.port }
      }
    }
  }

  private func more(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).foregroundStyle(.secondary).padding(.leading, 26).frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// A click opens beside the thread and a ⌘-click in the default browser, as in T3.
  private func open(_ found: LocalServer) {
    if NSApp.currentEvent?.modifierFlags.contains(.command) == true || !Actions.canAttach(model) {
      Actions.openExternally(found.url, on: server) { model.problem = $0 }
    } else {
      Actions.open(found.url, on: model)
    }
  }

  @ViewBuilder private func forward(_ found: LocalServer) -> some View {
    if let server, Forwards.shared.canForward(on: server) {
      let here = Forwards.shared.carried(server.id).first { $0.there == found.port }?.here
      let title = here.map { "Forwarded to localhost:\($0) on this Mac. Click to stop." } ?? "Forward to this Mac, for any app here"
      Button(title, systemImage: here == nil ? "cable.connector" : "cable.connector.slash") {
        if here != nil { return Forwards.shared.stop(port: found.port, on: server.id) }
        guard let url = WebURL(found.url) else { return }
        Task {
          do { _ = try await Forwards.shared.address(for: url, on: server) }
          catch { model.problem = "localhost:\(found.port) couldn’t be forwarded. \(error.localizedDescription)" }
        }
      }
      .labelStyle(.iconOnly).imageScale(.small).foregroundStyle(here == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint)).help(title)
    }
  }

  private func row(_ found: LocalServer) -> some View {
    HStack(spacing: 0) {
      Button { open(found) } label: {
        Label {
          VStack(alignment: .leading, spacing: 1) {
            Text("localhost:\(String(found.port))").lineLimit(1)
            Text([found.isFromTerminal ? "Terminal" : "Agent", found.processName].compactMap(\.self).joined(separator: " · "))
              .font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        } icon: {
          Image(systemName: "globe")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .help("Open \(found.url). ⌘-click opens it in the default browser.")
      forward(found)
      if let pid = found.pid, server?.capabilities["localServerStop"]?.bool == true {
        Button("Stop", systemImage: "stop.fill") { stop(found, pid: pid) }
          .labelStyle(.iconOnly).imageScale(.small).foregroundStyle(.secondary).disabled(stopping != nil).help("Stop this server")
      }
    }
  }

  private func stop(_ found: LocalServer, pid: Int) {
    guard let connection = server?.connection else { return }
    stopping = found.id
    Task {
      defer { stopping = nil }
      do { _ = try await connection.call("preview.stopLocalServer", ["pid": .number(Double(pid)), "port": .number(Double(found.port))]) }
      catch { model.problem = "Couldn’t stop the server. \(error.localizedDescription)" }
    }
  }
}

/// Finds out which server is on this Mac when it was paired through a network address.
struct HereFinder: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    let unsure = model.servers.filter { !$0.isThisMac && $0.status == .online }
    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
      .task(id: unsure.map(\.id)) {
        guard !Forwards.shared.treatsAllAsRemote else { return }
        for server in unsure where (try? await Tunnel(server.session).leadsHere()) == true { model.foundHere(server) }
      }
  }
}
