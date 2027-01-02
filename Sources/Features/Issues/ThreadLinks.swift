import O2Core
import SwiftUI
import T3Kit

/// The links between issues and threads, which the T3 server keeps.
enum ThreadLinks {
  private static func command(_ type: String, _ ref: IssueRef, thread: String, _ fields: [String: JSON] = [:]) -> JSON {
    ref.issue.adding(fields.merging([
      "type": JSON(type), "threadId": JSON(thread), "commandId": JSON(UUID().uuidString.lowercased()),
    ]) { $1 })
  }

  static func link(_ issue: Issue, to thread: String) -> JSON {
    command("thread.issue.link", issue.ref, thread: thread, [
      "projectId": JSON(issue.ref.project), "url": JSON(issue.url), "displayKey": JSON(issue.displayKey), "title": JSON(issue.title),
      "source": "manual",
    ])
  }

  static func unlink(_ ref: IssueRef, from thread: String) -> JSON { command("thread.issue.unlink", ref, thread: thread) }

  static func send(_ command: JSON, to server: Server?) async throws {
    guard let server, let connection = server.connection else { throw OfflineError(machine: server?.name ?? "This machine") }
    _ = try await connection.call("orchestration.dispatchCommand", command, limit: .seconds(60))
    // Rows and buttons read the links again.
    Tracking.shared.generation += 1
  }

  static func links(of thread: String, on server: Server?) async throws -> [JSON] {
    guard let server, let connection = server.connection else { throw OfflineError(machine: server?.name ?? "This machine") }
    let response = try await connection.call("orchestration.getThreadProjection", ["threadId": JSON(thread), "fields": []])
    return response["thread"]?.items("issues") ?? []
  }
}

/// Links the open issue to the thread beside it, or to one picked from a list.
struct LinkButton: View {
  @Environment(AppModel.self) private var model
  @Environment(IssueModel.self) private var issue
  @State private var isLinked = false
  @State private var busy = false

  private var beside: ThreadSummary? { model.selectedThread.flatMap { $0.serverId == issue.ref.server ? $0 : nil } }
  private var shown: Issue? { Issue(issue.data.adding(["projectId": JSON(issue.ref.project)]), server: issue.ref.server) }

  var body: some View {
    Group {
      if let beside {
        Button(isLinked ? "Unlink from This Thread" : "Link to This Thread") { toggle(beside) }
          .disabled(busy)
      } else {
        Button("Link to Thread…") { IssuesUI.shared.linking = shown }
      }
    }
    .task(id: "\(beside?.id ?? "") \(Tracking.shared.generation)") {
      guard let beside else { return }
      guard let links = try? await ThreadLinks.links(of: beside.id, on: model.server(issue.ref.server)) else { return }
      if !Task.isCancelled { isLinked = links.contains(where: issue.ref.isSame) }
    }
    .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { event in
      if IssueStep(event).what == "link", let beside { toggle(beside) }
    }
  }

  private func toggle(_ thread: ThreadSummary) {
    guard let shown else { return }
    let unlink = isLinked
    busy = true
    Task {
      defer { busy = false }
      do {
        let command = unlink ? ThreadLinks.unlink(issue.ref, from: thread.id) : ThreadLinks.link(shown, to: thread.id)
        try await ThreadLinks.send(command, to: model.server(issue.ref.server))
        isLinked = !unlink
        await issue.load()
      } catch { issue.failure = "Could not \(unlink ? "unlink" : "link") the issue. \(explain(error))" }
    }
  }
}

/// The threads an issue can be linked to: those on the machine it is read through.
struct ThreadPicker: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let issue: Issue
  @State private var search = ""
  @State private var linked = Set<String>()
  @State private var problem: String?
  @State private var busy = false

  private var server: Server? { model.server(issue.ref.server) }
  private var threads: [ThreadSummary] {
    (server?.shell.threads.values.filter { !$0.isArchived && !$0.isChild } ?? [])
      .filter { thread in
        search.isEmpty || thread.title.localizedStandardContains(search)
          || server?.project(thread.projectId)?.title.localizedStandardContains(search) == true
      }
      .sorted { $0.lastMessageAt > $1.lastMessageAt }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Link to Thread").font(.headline)
      Text("\(Keys.display(issue.displayKey, scope: issue.ref.scope)) · \(issue.title)").foregroundStyle(.secondary).lineLimit(2)
      SearchField("Search Threads or Projects", text: $search)
      List(threads) { thread in
        let done = linked.contains(thread.id)
        Button { link(thread) } label: {
          HStack {
            VStack(alignment: .leading) {
              Text(thread.title).lineLimit(1)
              Text(server?.project(thread.projectId)?.title ?? "").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if done { Text("Linked").foregroundStyle(.secondary) }
          }.contentShape(.rect)
        }.buttonStyle(.plain).disabled(done || busy)
      }.frame(height: 280)
      if threads.isEmpty {
        Text(search.isEmpty ? "No active threads found." : "No matching active threads on \(server?.name ?? "this machine").")
        if (model.servers.count) > 1 {
          Text("Threads on other machines can’t be linked here.").font(.callout).foregroundStyle(.secondary)
        }
      }
      if let problem { Text(problem).textSelection(.enabled) }
      HStack {
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }
    .padding(20).frame(width: 460)
    .task {
      let found = try? await Tracking.shared.call("issues.linkedThreads", issue.ref.issue, on: server)
      linked = Set(found?.items("threads").map { $0.text("id") } ?? [])
    }
    .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { event in
      let step = IssueStep(event)
      if step.what == "pick-thread", let thread = threads.first(where: { $0.title.localizedStandardContains(step.argument) }) { link(thread) }
    }
  }

  private func link(_ thread: ThreadSummary) {
    busy = true
    Task {
      defer { busy = false }
      do {
        try await ThreadLinks.send(ThreadLinks.link(issue, to: thread.id), to: server)
        dismiss()
      } catch { problem = "Could not link the issue. \(explain(error))" }
    }
  }
}

/// The issues row of the card beside a thread.
struct LinkedIssues: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  @State private var links = [JSON]()
  @State private var states = [IssueRef: IssueState]()
  @State private var revision = 0
  @State private var problem: String?
  @State private var expanded = false
  @State private var busy = false

  private var server: Server? { model.server(thread.serverId) }
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      let refs = links.compactMap { link in IssueRef(link, server: thread.serverId).map { (ref: $0, link: link) } }
      if let first = refs.first { row(ref: first.ref, link: first.link) }
      if refs.count > 1 {
        CardMoreRow(refs.count - 1, isOpen: expanded) { expanded.toggle() }
        if expanded { ForEach(refs.dropFirst(), id: \.ref) { row(ref: $0.ref, link: $0.link) } }
      }
      if let problem {
        Text(problem).font(.caption).textSelection(.enabled)
        Button("Retry") { revision += 1 }.buttonStyle(.link)
      }
    }
    .task(id: "\(server?.connection.map { "\(ObjectIdentifier($0))" } ?? "") \(revision) \(Tracking.shared.generation)") {
      do {
        let found = try await ThreadLinks.links(of: thread.id, on: server)
        try Task.checkCancellation()
        links = found
        problem = nil
        // A link keeps what the tracker said when it was made; the state is read live.
        for link in found {
          guard let ref = IssueRef(link, server: thread.serverId),
            let detail = try? await Tracking.shared.call("issues.detail", ref.input, on: server) else { continue }
          states[ref] = IssueState(detail["state"] ?? .null)
        }
      } catch { if !Task.isCancelled { problem = explain(error) } }
    }
    .onChange(of: thread) { revision += 1 }
    .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { event in
      let step = IssueStep(event)
      switch step.what {
      case "unfold": withAnimation(Motion.fold) { expanded.toggle() }
      case "row": print("[\(step.argument)] linked issues", links.map { $0.text("displayKey") }, "| problem", problem ?? "none")
      default: break
      }
    }
  }

  private func row(ref: IssueRef, link: JSON) -> some View {
    let url = link.text("url"), key = link.text("displayKey"), state = states[ref]
    return HStack {
      Button { model.show(Panel(.issue, ref.panelValue, title: key)) } label: {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Image(systemName: state?.symbol ?? Page.issues.symbol)
            .foregroundStyle(state.map { $0.isOpen ? Color.softGreen : $0.isDropped ? .gray : .softPurple } ?? .secondary).frame(width: 18)
            .accessibilityLabel(state?.title ?? "Issue")
          VStack(alignment: .leading, spacing: 2) {
            Text(link.text("title")).lineLimit(2)
            Text("\(Keys.display(key, scope: ref.scope)) · \(TrackerKind.name(ref.tracker))").font(.caption).foregroundStyle(.secondary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.buttonStyle(CardButtonStyle())
      Menu("More", systemImage: "ellipsis") {
        IssueLinkItems(url: url, key: key)
        Button("Unlink") { unlink(ref) }.disabled(busy)
      }.labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().menuStyle(.borderlessButton)
    }
  }

  private func unlink(_ ref: IssueRef) {
    busy = true
    Task {
      defer { busy = false }
      do { try await ThreadLinks.send(ThreadLinks.unlink(ref, from: thread.id), to: server) }
      catch { problem = "Could not unlink the issue. \(explain(error))" }
    }
  }
}

/// Links an issue to a thread by its address.
struct LinkIssueSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let thread: ThreadSummary
  @State var input = ""
  @State private var problem: String?
  @State private var busy = false

  private var server: Server? { model.server(thread.serverId) }
  private var parsed: IssueRef? {
    guard let url = Web.url(input.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
    return IssueLinks.resolve(
      url, projects: IssueList.projects(server.map { [$0] } ?? []), preferred: thread.projectId,
      trackers: Tracking.shared.connections[thread.serverId])
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Link Issue").font(.headline)
      TextField("Issue link", text: $input).textFieldStyle(.roundedBorder).onSubmit(link)
      if !input.isEmpty && parsed == nil {
        Text("Paste the full link of an issue from one of this machine’s projects.").font(.caption).foregroundStyle(.secondary)
      }
      if let problem { Text(problem).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
      HStack {
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Link", action: link).keyboardShortcut(.defaultAction).disabled(parsed == nil || busy)
      }
    }
    .padding(20).frame(width: 400)
    .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { event in
      if IssueStep(event).what == "link-confirm" { link() }
    }
  }

  /// The link records what the tracker calls the issue, so it is read first.
  private func link() {
    guard let ref = parsed, !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        let detail = try await Tracking.shared.call("issues.detail", ref.input, on: server)
        guard let issue = Issue(detail.adding(["projectId": JSON(ref.project)]), server: ref.server) else { return }
        try await ThreadLinks.send(ThreadLinks.link(issue, to: thread.id), to: server)
        dismiss()
      } catch { problem = "Could not link the issue. \(explain(error))" }
    }
  }
}
