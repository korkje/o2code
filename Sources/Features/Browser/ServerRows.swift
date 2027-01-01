import O2Core
import SwiftUI
import T3Kit

/// The details card's web servers that the thread's terminals and agent started (ThreadServersPanel).
struct ServerRows: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  @State private var found: [LocalServer] = []
  @State private var limit = 4
  @State private var stopping: LocalServer.ID?

  private var server: Server? { model.server(thread.serverId) }

  var body: some View {
    // Always there, so it can go on looking.
    VStack(alignment: .leading, spacing: 2) {
      if !found.isEmpty {
        CardHeading("Servers")
        ForEach(found.prefix(limit)) { row($0) }
        if found.count > limit {
          Button { limit = found.count } label: {
            Text("Show \(found.count - limit) More").foregroundStyle(.secondary).padding(.leading, 26).frame(maxWidth: .infinity, alignment: .leading)
          }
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

  private func row(_ found: LocalServer) -> some View {
    HStack(spacing: 0) {
      Button { if let url = URL(string: found.url) { model.open(link: url) } } label: {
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
      .help("Open \(found.url)")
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
