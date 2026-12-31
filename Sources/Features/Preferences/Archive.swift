import O2Core
import SwiftUI
import T3Kit

/// A thread put away, from a server's archive.
struct Archived: Identifiable, Equatable {
  let server: Server.ID
  let serverName: String
  let id: String
  let title: String
  let projectTitle: String
  let path: String
  let archived: Date?
  let created: Date?

  var key: String { "\(server) \(id)" }

  static func list(_ snapshot: JSON, server: Server.ID, name: String) -> [Archived] {
    let projects = Dictionary(
      (snapshot["projects"]?.array ?? []).compactMap { project in project["id"]?.string.map { ($0, project) } }, uniquingKeysWith: { $1 })
    return (snapshot["threads"]?.array ?? []).compactMap { thread in
      guard let id = thread["id"]?.string else { return nil }
      let project = thread["projectId"]?.string.flatMap { projects[$0] }
      return Archived(
        server: server, serverName: name, id: id, title: thread["title"]?.string ?? "Untitled",
        projectTitle: project?["title"]?.string ?? "No project", path: project?["workspaceRoot"]?.string ?? "",
        archived: thread["archivedAt"]?.date, created: thread["createdAt"]?.date)
    }
  }

  /// By project name, newest first in each, as T3 lists them.
  static func groups(_ threads: [Archived], matching query: String) -> [(title: String, threads: [Archived])] {
    let query = query.trimmingCharacters(in: .whitespaces)
    let shown = query.isEmpty ? threads : threads.filter { thread in
      [thread.title, thread.projectTitle, thread.path, thread.serverName].contains { $0.localizedStandardContains(query) }
    }
    return Dictionary(grouping: shown) { "\($0.server) \($0.path) \($0.projectTitle)" }.values
      .map { group in
        (title: group[0].projectTitle, threads: group.sorted { ($0.archived ?? $0.created ?? .distantPast) > ($1.archived ?? $1.created ?? .distantPast) })
      }
      .sorted { ($0.title.lowercased(), $0.threads[0].server) < ($1.title.lowercased(), $1.threads[0].server) }
  }
}

/// Archived threads by project, to bring back or delete.
struct ArchivePane: View {
  var body: some View {
    Pane { servers in ArchiveList(servers: servers) }
  }
}

private struct ArchiveList: View {
  @Environment(AppModel.self) private var model
  let servers: [Server]
  @State private var threads: [Server.ID: [Archived]] = [:]
  @State private var failures: [Server.ID: String] = [:]
  @State private var query = ""
  @State private var deleting: Archived?

  private var store: Store { .shared }

  var body: some View {
    let all = servers.flatMap { threads[$0.id] ?? [] }
    let groups = Archived.groups(all, matching: query)
    Page {
      Section {
        TextField("Search Archived Threads", text: $query, prompt: Text("Title, project or machine")).labelsHidden()
          .textFieldStyle(.roundedBorder).id("archive")
      }
      ForEach(servers.filter { failures[$0.id] != nil }) { server in
        Section {
          LabeledContent {
            Button("Retry") { Task { await load(server) } }
          } label: {
            Text("Could not load archived threads from \(server.name)")
            Text(failures[server.id] ?? "")
          }
        }
      }
      if all.isEmpty, failures.isEmpty {
        if servers.contains(where: { threads[$0.id] == nil && $0.status == .online }) {
          ProgressView("Loading archived threads").frame(maxWidth: .infinity)
        } else {
          ContentUnavailableView("No Archived Threads", systemImage: "archivebox", description: Text("Threads you archive stay here and can be restored at any time."))
        }
      } else if groups.isEmpty, !all.isEmpty {
        ContentUnavailableView("No Matching Archived Threads", systemImage: "magnifyingglass", description: Text("Try another title, project or machine."))
      }
      ForEach(groups, id: \.threads.first?.key) { group in
        Section(servers.count > 1 ? "\(group.title) · \(group.threads[0].serverName)" : group.title) {
          ForEach(group.threads) { row($0) }
        }
      }
    }
    .confirmationDialog(
      "Delete “\(deleting?.title ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting
    ) { thread in
      Button("Delete Thread", role: .destructive) { send(.delete(threadId: thread.id), thread) }
    } message: { _ in
      Text("This deletes the thread and its chat history. It can’t be undone.")
    }
    .background {
      ForEach(servers) { server in
        Color.clear.task(id: server.connection.map(ObjectIdentifier.init)) { await follow(server) }
      }
    }
  }

  private func row(_ thread: Archived) -> some View {
    let server = model.server(thread.server)
    return LabeledContent {
      Button("Unarchive") { send(.unarchive(threadId: thread.id), thread) }
      Button("Delete…", role: .destructive) { deleting = thread }
    } label: {
      Text(thread.title)
      Text([thread.archived.map { "Archived \(Self.ago($0))" }, thread.created.map { "Created \(Self.ago($0))" }].compactMap(\.self).joined(separator: " · "))
    }
    .disabled(server?.status != .online)
    .contextMenu {
      Button("Unarchive") { send(.unarchive(threadId: thread.id), thread) }
      Button("Delete…", role: .destructive) { deleting = thread }
    }
  }

  private static func ago(_ date: Date) -> String { date.formatted(.relative(presentation: .named)) }

  private func send(_ command: Command, _ thread: Archived) {
    guard let server = model.server(thread.server) else { return }
    Task {
      let request = command.request()
      if await store.call(server, request.method, request.payload) != nil { await load(server) }
    }
  }

  private func load(_ server: Server) async {
    guard server.status == .online, let connection = server.connection else { return }
    do {
      let snapshot = try await connection.call("orchestration.getArchivedShellSnapshot", [:], limit: .seconds(60))
      threads[server.id] = Archived.list(snapshot, server: server.id, name: server.name)
      failures[server.id] = nil
    } catch {
      failures[server.id] = Failures.describe(error)
    }
  }

  /// Read again when another client archives, restores or deletes a thread.
  private func follow(_ server: Server) async {
    await load(server)
    guard let connection = server.connection else { return }
    try? await connection.stream(Shell.method, Shell.request) { items in
      let changed = items.contains { item in
        let id = item["thread"]?["id"]?.string ?? item["threadId"]?.string
        return item["kind"]?.string == "thread.removed" || item["location"]?.string == "archive"
          || (item["kind"]?.string == "thread.updated" && threads[server.id]?.contains { $0.id == id } == true)
      }
      if changed { await load(server) }
    }
  }
}
