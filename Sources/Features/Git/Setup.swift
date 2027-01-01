import Foundation
import O2Core
import SwiftUI
import T3Kit

/// The setup of a thread's new worktree, as `subscribeWorktreeSetup` reports it.
struct WorktreeSetup: Equatable {
  struct Stage: Equatable, Identifiable {
    var id: String
    var status: String
    var detail: String?
    var percent: Int?
    var tail: [String]
  }

  var phase: String
  var branch: String?
  var baseRef: String?
  var worktree: String?
  var scriptName: String?
  var scriptCommand: String?
  var terminalId: String?
  var stages: [Stage]
  var error: String?
  var endedAt: Date?

  init?(_ json: JSON) {
    guard let phase = json["phase"]?.string else { return nil }
    self.phase = phase
    branch = json["branch"]?.string
    baseRef = json["baseRef"]?.string
    worktree = json["worktreePath"]?.string
    scriptName = json["setupScript"]?["name"]?.string
    scriptCommand = json["setupScript"]?["command"]?.string
    terminalId = json["setupScript"]?["terminalId"]?.string
    error = json["error"]?.string
    endedAt = json["endedAt"]?.date
    stages = (json["stages"]?.array ?? []).compactMap { stage in
      guard let id = stage["id"]?.string else { return nil }
      return Stage(
        id: id, status: stage["status"]?.string ?? "pending", detail: stage["detail"]?.string, percent: stage["percent"]?.int,
        tail: (stage["tail"]?.array ?? []).compactMap(\.string))
    }
  }

  var title: String {
    switch phase {
    case "running": "Setting up worktree…"
    case "done": stages.contains { $0.status == "failed" } ? "Worktree ready, setup script failed" : "Worktree ready"
    case "cancelled": "Worktree setup cancelled"
    case "failed": "Worktree setup failed"
    default: "Worktree setup"
    }
  }

  func label(_ stage: Stage) -> String {
    switch stage.id {
    case "check-project": "Check project and base branch"
    case "fetch": "Fetch base branch"
    case "checkout": "Check out files"
    case "submodules": "Init submodules"
    case "setup-script": scriptName ?? "Run setup script"
    case "agent": "Start agent"
    default: stage.id.replacing("-", with: " ").capitalized
    }
  }

  /// The first stages can't be interrupted yet.
  var canCancel: Bool { phase == "running" && !stages.contains { $0.id == "check-project" && $0.status == "running" } }

  /// Whether it still has something to say (resolveVisibleWorktreeSetup). `followUp` is when the
  /// latest message after the first was sent; `agentStarted` whether any turn has begun.
  func isVisible(followUp: Date?, agentStarted: Bool) -> Bool {
    if phase == "running" { return true }
    if let followUp, (endedAt ?? .distantPast) <= followUp { return false }
    if phase != "done" || !agentStarted { return true }
    return stages.contains { $0.status == "failed" }
  }

  /// The runs whose failed or stopped preparation can be run again (workspacePreparationRetryRunIds).
  static func retryableRuns(_ projection: JSON) -> [String] {
    var stopped: [String: String] = [:]
    for run in projection["runs"]?.array ?? [] {
      guard let id = run["id"]?.string, let preparation = run["workspacePreparation"], let status = run["status"]?.string else { continue }
      if status == "failed"
        || (status == "interrupted" && run["startedAt"]?.string == nil && preparation["type"]?.string == "worktree")
      {
        stopped[id] = status
      }
    }
    var found: [String] = []
    for row in projection["turnItems"]?.array ?? [] {
      let item = row["item"] ?? row
      guard let run = item["runId"]?.string, let status = stopped[run], !found.contains(run) else { continue }
      let failed = status == "failed" && item["type"]?.string == "error" && item["status"]?.string == "failed"
        && item["failure"]?["code"]?.string == "workspace_preparation_failed"
      let interrupted = status == "interrupted" && item["type"]?.string == "command_execution"
        && item["input"]?.string == "Preparing workspace" && item["status"]?.string == "interrupted"
      if failed || interrupted { found.append(run) }
    }
    return found
  }
}

struct SetupBanner: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadModel

  var body: some View {
    if let summary = model.thread(thread.id) { SetupCard(thread: summary) }
  }
}

/// Above the message box while a new worktree is being set up, and when that went wrong.
struct SetupCard: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  @State private var snapshot: (thread: Ref, setup: WorktreeSetup?)?
  @State private var retryable: [String] = []
  @State private var isExpanded = false

  private var setup: WorktreeSetup? {
    guard let snapshot, snapshot.thread == thread.ref, let setup = snapshot.setup else { return nil }
    let runs = model.openThread?.detail.runs.values.sorted { $0.ordinal < $1.ordinal } ?? []
    let followUp = runs.count > 1 ? runs.last?.startedAt : nil
    return setup.isVisible(followUp: followUp, agentStarted: runs.contains { $0.startedAt != nil && $0.status != "preparing" }) ? setup : nil
  }

  var body: some View {
    let connection = model.server(thread.serverId)?.connection
    VStack(alignment: .leading, spacing: 0) {
      if let setup {
        content(setup).buttonStyle(.plain).padding(.horizontal, 14).padding(.vertical, 10)
          .glassEffect(.regular, in: .rect(cornerRadius: 20))
      } else if !retryable.isEmpty {
        HStack {
          Label("Worktree setup failed", systemImage: "exclamationmark.triangle").fontWeight(.medium)
          Spacer()
          Button("Try Again", action: retry)
        }
        .padding(.horizontal, 14).padding(.vertical, 10).glassEffect(.regular, in: .rect(cornerRadius: 20))
      }
    }
    .task(id: Followed(Checkout(server: thread.serverId, folder: thread.id), connection, more: thread.worktree == nil ? 0 : 1)) {
      retryable = []
      guard let connection else { return }
      let payload: JSON = ["threadId": .string(thread.id), "includeProjectCheck": true]
      try? await connection.stream("subscribeWorktreeSetup", payload) { values in
        for value in values { snapshot = (thread.ref, WorktreeSetup(value)) }
      }
    }
    .task(id: [thread.status.rawValue, snapshot?.setup?.phase ?? ""]) {
      let phase = snapshot?.thread == thread.ref ? snapshot?.setup?.phase : nil
      guard thread.status == .failed || phase == "failed" || phase == "cancelled", let connection else {
        return retryable = []
      }
      let found = WorktreeSetup.retryableRuns(await connection.projection(of: thread.id))
      if !Task.isCancelled { retryable = found }
    }
  }

  private func content(_ setup: WorktreeSetup) -> some View {
    let active = setup.stages.last { $0.status == "running" } ?? setup.stages.last { $0.status == "failed" }
    let shown = isExpanded ? setup.stages : [active].compactMap(\.self)
    return VStack(alignment: .leading, spacing: 3) {
      Button { withAnimation(Motion.fold) { isExpanded.toggle() } } label: {
        HStack(spacing: 8) {
          Group {
            switch setup.phase {
            case "running": ProgressView().controlSize(.small)
            case "failed": Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            default: Image(systemName: "shippingbox").foregroundStyle(.secondary)
            }
          }
          .frame(width: 18)
          Text(setup.title).lineLimit(2).multilineTextAlignment(.leading)
          Spacer(minLength: 4)
          Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary).rotationEffect(.degrees(isExpanded ? 90 : 0))
        }
        .contentShape(.rect)
      }
      .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
      VStack(alignment: .leading, spacing: 3) {
        ForEach(shown) { stage(setup, $0) }
        if let error = setup.error {
          Text(error).foregroundStyle(.secondary).lineLimit(isExpanded ? nil : 3).textSelection(.enabled)
        }
        if isExpanded {
          if let branch = setup.branch { detail("Branch", branch) }
          if let base = setup.baseRef { detail("Base", base) }
          if let worktree = setup.worktree { detail("Path", worktree) }
          if let command = setup.scriptCommand { detail("Setup command", command) }
        }
        HStack(spacing: 10) {
          if setup.phase == "running" && setup.canCancel { Button("Cancel", action: cancel) }
          if !retryable.isEmpty && setup.phase != "running" { Button("Try Again", action: retry) }
          if let terminal = setup.terminalId {
            Button("Open Terminal") {
              model.requestedTerminal = terminal
              model.showsTerminal = true
            }
          }
        }
        .buttonStyle(.link)
      }
      .font(.callout).padding(.leading, 34).padding(.trailing, 8)
    }
  }

  private func stage(_ setup: WorktreeSetup, _ stage: WorktreeSetup.Stage) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      HStack(spacing: 5) {
        Image(systemName: symbol(stage.status)).imageScale(.small).foregroundStyle(stage.status == "failed" ? .red : .secondary)
        Text(setup.label(stage))
        if stage.id == "checkout", let percent = stage.percent, stage.status == "running" { Text("\(percent)%").monospacedDigit() }
        if stage.status == "skipped" { Text(stage.detail ?? "skipped").foregroundStyle(.secondary).lineLimit(1) }
      }
      .accessibilityElement(children: .combine)
      .accessibilityValue(stage.status)
      if stage.status == "running" || stage.status == "failed", !stage.tail.isEmpty {
        Text(stage.tail.suffix(4).joined(separator: "\n"))
          .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
      }
    }
  }

  private func detail(_ name: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(name).font(.caption).foregroundStyle(.secondary)
      Text(value).font(.callout).lineLimit(3).truncationMode(.middle).textSelection(.enabled)
    }
  }

  private func symbol(_ status: String) -> String {
    switch status {
    case "done": "checkmark.circle"
    case "running": "circle.dotted"
    case "failed": "xmark.circle"
    case "warning": "exclamationmark.circle"
    case "skipped": "minus.circle"
    default: "circle"
    }
  }

  private func cancel() {
    guard let connection = model.server(thread.serverId)?.connection else { return }
    Task {
      do { _ = try await connection.call("worktreeSetup.cancel", ["threadId": .string(thread.id)]) } catch {
        model.problem = "Couldn’t cancel the setup. \(Failures.describe(error))"
      }
    }
  }

  private func retry() {
    guard let connection = model.server(thread.serverId)?.connection, let run = retryable.last else { return }
    retryable = []
    let command: JSON = [
      "type": "prepared-run.retry", "commandId": .string(UUID().uuidString.lowercased()), "threadId": .string(thread.id),
      "runId": .string(run),
    ]
    Task {
      do { _ = try await connection.call("orchestration.dispatchCommand", command, limit: .seconds(60)) } catch {
        model.problem = "Couldn’t try the setup again. \(Failures.describe(error))"
      }
    }
  }
}

extension Connection {
  /// One snapshot of a thread, for what the app's thread model leaves out.
  func projection(of threadId: String) async -> JSON {
    struct Done: Error { var projection: JSON }
    do {
      try await stream(ThreadDetail.method, ThreadDetail.request(threadId)) { items in
        for item in items { if let projection = item["projection"] { throw Done(projection: projection) } }
      }
    } catch let done as Done {
      return done.projection
    } catch {}
    return .null
  }
}
