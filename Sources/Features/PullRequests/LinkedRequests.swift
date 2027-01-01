import AppKit
import O2Core
import SwiftUI
import T3Kit

struct LinkedRequests: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  @State private var links = [JSON]()
  @State private var revision = 0
  /// Bumped when the host may have something new, which is rarer than the thread changing.
  @State private var stale = 0
  @State private var problem: String?
  @State private var busy = false
  /// The threads that show all their pull requests.
  @AppStorage("pullRequests.unfolded") private var unfolded = ""
  private var connection: Connection? { model.server(thread.serverId)?.connection }

  var body: some View {
    let ordered = Self.ordered(links)
    let isOpen = unfolded.split(separator: " ").contains(Substring(thread.id))
    let watching = links.filter(Self.isWatched).count
    VStack(alignment: .leading, spacing: 2) {
      if watching > 0 {
        Text("Watching \(watching) pull request\(watching == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
          .help("The agent wakes when checks finish, someone comments, or the branch conflicts")
      }
      if let current = ordered.first { row(current) }
      // It stays above the rows it shows, so the same place folds them again.
      if ordered.count > 1 {
        Button { withAnimation(Motion.fold) { unfold(!isOpen) } } label: {
          Label(isOpen ? "Show Less" : "Show \(ordered.count - 1) More", systemImage: isOpen ? "chevron.up" : "chevron.down")
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(CardButtonStyle()).foregroundStyle(.secondary)
        if isOpen { ForEach(ordered.dropFirst(), id: \.self) { row($0) } }
      }
      if let problem {
        Text(problem).font(.caption)
        Button("Retry") { revision += 1 }.buttonStyle(.link)
      }
    }
    .task(id: connection.map(ObjectIdentifier.init)) {
      revision += 1
      await watch(connection) { revision += 1; stale += 1 }
    }
    .task(id: revision) {
      guard let connection else { problem = "This machine is offline."; return }
      do {
        let response = try await connection.call("orchestration.getThreadProjection", ["threadId": JSON(thread.id), "fields": []])
        try Task.checkCancellation()
        links = Self.visible(response["thread"] ?? .null)
        problem = nil
      } catch { if !Task.isCancelled { problem = explain(error) } }
    }
    .onChange(of: thread) { revision += 1 }
    .onChange(of: RequestLinking.shared.revision) { revision += 1 }
  }

  @ViewBuilder private func row(_ item: JSON) -> some View {
    if let ref = Request(item.adding(["projectId": item["projectId"] ?? JSON(thread.projectId)]), server: thread.serverId) {
      LinkedRow(ref: ref, item: item, stale: stale, linking: busy, unlink: { unlink(ref) }) { unwatch(ref) }.id(item)
    }
  }

  private func unfold(_ isOpen: Bool) {
    var threads = unfolded.split(separator: " ").map(String.init).filter { $0 != thread.id }
    if isOpen { threads.append(thread.id) }
    unfolded = threads.suffix(200).joined(separator: " ")
  }

  /// The one the thread is about first: the open one linked last, or else the one that changed last.
  /// The others follow, those that changed last on top.
  static func ordered(_ links: [JSON]) -> [JSON] {
    // All times come from one server in one format, so they sort as text.
    func changed(_ link: JSON) -> String { link["snapshot"]?["updatedAt"]?.string ?? link.text("linkedAt") }
    let sorted = links.enumerated().sorted { (changed($0.element), $1.offset) > (changed($1.element), $0.offset) }.map(\.element)
    let open = sorted.filter { $0["snapshot"]?["state"]?.string == "open" }
    guard let current = open.max(by: { $0.text("linkedAt") < $1.text("linkedAt") }) ?? sorted.first,
      let place = sorted.firstIndex(of: current) else { return [] }
    return [current] + sorted[..<place] + sorted[(place + 1)...]
  }

  /// A watch on a pull request that is still open (ThreadDetailsPrRow).
  static func isWatched(_ link: JSON) -> Bool {
    link["watch"]?.isNull == false && link.text("source") != "stack-dismissed" && (link["snapshot"]?["state"]?.string ?? "open") == "open"
  }

  static func visible(_ thread: JSON) -> [JSON] {
    let links = thread.items("pullRequests")
    var rows = links.filter { $0.text("source") != "stack-dismissed" }
    for key in ["linkedPullRequest", "branchPullRequest"] {
      if let item = thread[key], let url = item["url"]?.string,
        !(links + rows).contains(where: { $0.text("url") == url }) { rows.append(item) }
    }
    return rows
  }

  private func unlink(_ ref: Request) { send(ref.link(thread.id, url: nil)) }

  private func unwatch(_ ref: Request) { send(ref.unwatch(thread.id)) }

  private func send(_ command: JSON) {
    guard let connection else { problem = "This machine is offline."; return }
    busy = true
    Task {
      defer { busy = false }
      do {
        _ = try await connection.call("orchestration.dispatchCommand", command, limit: .seconds(60))
        revision += 1
      } catch { problem = explain(error) }
    }
  }
}

/// Links a pull request to a thread by its address or number.
struct LinkRequestSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let thread: ThreadSummary
  @State private var input = ""
  @State private var problem: String?
  @State private var busy = false

  private var parsed: (ref: Request, url: String)? {
    let repository = model.project(thread.projectRef)?.repository
    return Request.named(input, repository: repository, project: thread.projectId, server: thread.serverId)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Link Pull Request").font(.headline)
      TextField("URL or #number", text: $input).textFieldStyle(.roundedBorder).onSubmit(link)
      if !input.isEmpty && parsed == nil { Text("Paste the full pull request URL.").font(.caption).foregroundStyle(.secondary) }
      if let problem { Text(problem).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
      HStack {
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Link", action: link).keyboardShortcut(.defaultAction).disabled(parsed == nil || busy)
      }
    }
    .padding(20).frame(width: 400)
  }

  private func link() {
    guard let parsed, !busy else { return }
    guard let connection = model.server(thread.serverId)?.connection else { problem = "This machine is offline."; return }
    busy = true
    Task {
      defer { busy = false }
      do {
        _ = try await connection.call("orchestration.dispatchCommand", parsed.ref.link(thread.id, url: parsed.url), limit: .seconds(60))
        RequestLinking.shared.revision += 1
        dismiss()
      } catch { problem = explain(error) }
    }
  }
}

/// Asked for from the Thread menu, so it does not need the details card.
@Observable final class RequestLinking {
  static let shared = RequestLinking()
  var thread: ThreadSummary?
  /// Bumped when something was linked, for the rows to read again.
  var revision = 0
}

struct RequestLinkingHost: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var linking = RequestLinking.shared
    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
      .sheet(item: $linking.thread) { LinkRequestSheet(thread: $0).environment(model) }
  }
}

/// One linked pull request, with the one thing T3 offers for it (ThreadDetailsPrRow).
private struct LinkedRow: View {
  @Environment(AppModel.self) private var model
  let ref: Request
  let item: JSON
  let stale: Int
  let linking: Bool
  let unlink: () -> Void
  let stopWatching: () -> Void
  @State private var detail = JSON.null
  @State private var confirming: String?
  @State private var head: JSON?
  @State private var busy = false
  @State private var refusal: String?
  @State private var changes = 0
  @AppStorage("pullRequests.mergeMethod") private var lastMethod = "merge"
  private var connection: Connection? { model.server(ref.server)?.connection }
  private var snapshot: JSON { item["snapshot"] ?? .null }
  /// What the host has now wins over what was noted when it was linked.
  private var shown: JSON { detail.isNull ? snapshot : detail }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack {
        Button { model.show(ref.panel) } label: {
          HStack(alignment: .top, spacing: 8) {
            PullRequestIcon(size: 13).foregroundStyle(.secondary).frame(width: 18).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
              Text("\(ref.label)  \(shown["title"]?.string ?? ref.repository)").lineLimit(2)
              HStack {
                Text(shown.stateLabel.isEmpty ? ref.host : shown.stateLabel)
                StatusMark(state: detail.isNull ? snapshot.text("checksState") : Permissions(detail: detail).checksState ?? "")
                StatusMark(state: shown.text("reviewDecision"))
              }.font(.caption).foregroundStyle(.secondary)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(CardButtonStyle())
        if LinkedRequests.isWatched(item) {
          Button("Stop Watching #\(ref.number)", systemImage: "eye", action: stopWatching)
            .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(linking)
            .help("Watching: the agent wakes when checks finish, someone comments, or the branch conflicts. Click to stop.")
        }
        if busy { ProgressView().controlSize(.small) } else { action.controlSize(.small) }
        Menu("More", systemImage: "ellipsis") {
          RequestLinks(ref: ref, data: item)
          if LinkedRequests.isWatched(item) { Button("Stop Watching", action: stopWatching).disabled(linking) }
          Button("Unlink", action: unlink).disabled(linking)
        }.labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().menuStyle(.borderlessButton)
      }
      if let refusal { Text(refusal).font(.caption).textSelection(.enabled) }
    }
    .task(id: [stale, changes, connection == nil ? 0 : 1]) {
      await read()
      // The task ends with the card, and the loop when nothing is running.
      while Checks.running(detail) {
        do { try await Task.sleep(for: Checks.wait) } catch { return }
        if Self.onScreen { await readChecks() }
      }
    }
    .confirmationDialog("Merge pull request?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                        titleVisibility: .visible, presenting: confirming) { method in
      Button("Merge") { act("merge", method: method, head: head) }
    } message: { method in Text(Merge.question(number: ref.number, method: method)) }
  }

  @ViewBuilder private var action: some View {
    let access = Permissions(detail: detail)
    switch access.rowAction {
    case .resolve:
      Button("Resolve") { Handoff.conflicts(detail, inThisThread: true).write(into: model) }
        .help("Resolve the conflicts in this thread")
    case .ready:
      Button("Ready") { act("ready") }.help("Mark this pull request as ready for review")
    case .fix:
      // Only the failing checks: the conversation is not read for a row.
      Button("Fix") { Handoff.fix(detail, activity: .null, inThisThread: true).write(into: model) }
        .help("Fix the failing checks in this thread")
    case .merge:
      Button("Merge") { askToMerge() }
        .disabled(detail.has("unresolvedThreadsBlockMerge"))
        .help(detail.has("unresolvedThreadsBlockMerge") ? Permissions.threadsBlockMerge : "Merge this pull request")
    case nil: EmptyView()
    }
  }

  private func read() async {
    guard let connection, !["merged", "closed"].contains(snapshot.text("state")) || changes > 0 else { return }
    guard let found = try? await PullRequestsFeature.read("detail", ref.input, from: connection), !Task.isCancelled else { return }
    detail = found
  }

  private static var onScreen: Bool {
    !NSApp.isHidden && NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized }
  }

  /// The checks alone where the server can tell them, which costs the host far less.
  private func readChecks() async {
    guard model.server(ref.server)?.capabilities["pullRequestChecks"]?.bool == true else { return await read() }
    guard let connection, let found = try? await PullRequestsFeature.read("checks", ref.input, from: connection), !Task.isCancelled
    else { return }
    detail = Checks.resolve(detail, with: found, newer: true)
  }

  private func askToMerge() {
    guard let connection else { refusal = "This machine is offline."; return }
    busy = true
    let detail = detail
    Task {
      defer { busy = false }
      do {
        let access = Permissions(detail: detail)
        let stack = access.host.has("stackActions") ? try await PullRequestsFeature.read("stack", ref.input, from: connection) : .null
        if let reason = Merge.refusal(detail, stack: stack) { refusal = reason; return }
        let settings = try? await connection.call("server.getSettings")
        refusal = nil
        head = detail["headSha"]
        confirming = Merge.method(access.merges, project: settings.flatMap { Merge.projectDefault($0, project: ref.project) }, last: lastMethod)
      } catch { refusal = Permissions.failure("merge", explain(error)) }
    }
  }

  private func act(_ action: String, method: String? = nil, head: JSON? = nil) {
    guard let connection else { refusal = "This machine is offline."; return }
    let request = Change.action(action, method).request(ref, head: head)
    busy = true
    Task {
      defer { busy = false }
      do {
        _ = try await connection.call(request.method, request.input, limit: .seconds(60))
        refusal = nil
      } catch { refusal = Permissions.failure(action, explain(error)) }
      changes += 1
    }
  }
}
