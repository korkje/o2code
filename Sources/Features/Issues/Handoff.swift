import O2Core
import SwiftUI
import T3Kit

/// Starts a thread on an issue. The issue is linked once the message has been sent and the thread
/// exists, as long as the message still names it.
@Observable final class Handoff {
  static let shared = Handoff()

  private struct Waiting {
    var issue: Issue
    /// The threads there were, so one opened from the sidebar is never taken for the new one.
    var known: Set<String>
  }
  private var waiting: Waiting?

  static func prompt(_ url: String, after written: String) -> String {
    let task = "Work on this issue: \(url)"
    let kept = written.trimmingCharacters(in: .whitespacesAndNewlines)
    if kept.contains(url) { return written }
    return kept.isEmpty ? task : "\(kept)\n\n\(task)"
  }

  static func start(_ issue: Issue, in model: AppModel) {
    let known = Set(model.server(issue.ref.server)?.shell.threads.keys.map { $0 } ?? [])
    model.destination = .newThread(Ref(server: issue.ref.server, id: issue.ref.project))
    model.draft = prompt(issue.url, after: model.draft)
    shared.waiting = Waiting(issue: issue, known: known)
  }

  /// What to link now that `thread` is open with `message` as its first.
  func take(thread: ThreadSummary, message: String) -> Issue? {
    guard let waiting, thread.serverId == waiting.issue.ref.server, thread.projectId == waiting.issue.ref.project,
      !waiting.known.contains(thread.id) else { return nil }
    self.waiting = nil
    return message.contains(waiting.issue.url) ? waiting.issue : nil
  }

  var isWaiting: Bool { waiting != nil }
}

/// Always there: links a thread started from an issue, and learns what Linear links need.
struct IssuesBackground: View {
  @Environment(AppModel.self) private var model

  private var connections: [ObjectIdentifier] { model.servers.compactMap { $0.connection.map(ObjectIdentifier.init) } }

  private var firstMessage: String? {
    guard Handoff.shared.isWaiting, let entries = model.openThread?.detail.entries else { return nil }
    for entry in entries { if case .user(let text, _) = entry.content { return text } }
    return nil
  }

  var body: some View {
    @Bindable var ui = IssuesUI.shared
    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
      .task(id: connections) {
        for server in model.servers {
          if await Tracking.shared.readAbilities(of: server)?.issues == true { await Tracking.shared.readConnections(of: server) }
        }
      }
      .onChange(of: firstMessage) { _, message in
        guard let message, let thread = model.selectedThread, model.openThread?.id.id == thread.id,
          let issue = Handoff.shared.take(thread: thread, message: message) else { return }
        Task {
          do { try await ThreadLinks.send(ThreadLinks.link(issue, to: thread.id), to: model.server(thread.serverId)) }
          catch { model.problem = "The thread started, but the issue could not be linked to it. \(explain(error))" }
        }
      }
      .sheet(isPresented: $ui.composing) { NewIssueSheet() }
      .sheet(item: $ui.linking) { ThreadPicker(issue: $0) }
      .sheet(item: $ui.linkingTo) { LinkIssueSheet(thread: $0, input: ui.address) }
      .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { event in
        let step = IssueStep(event)
        if step.what == "link-url" { (ui.address, ui.linkingTo) = (step.argument, model.selectedThread) }
      }
  }
}
