import O2Core
import SwiftUI
import T3Kit

/// The details card's rows for the open thread: the runs that are about it and the scheduled tasks
/// that post to it.
struct CardRow: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  @State private var runs: [WorkflowRun] = []
  @State private var questions: [WorkflowQuestion] = []

  private var server: Server? { model.server(thread.serverId) }

  /// Threads of agent steps are named after their run.
  private var isStep: Bool { thread.id.hasPrefix("workflow:") }

  var body: some View {
    let feed = Automations.shared.feed(thread.serverId)
    let tasks = feed.tasks.filter { $0.threadId == thread.id }
    // Always there, so it can ask once the server is known.
    VStack(alignment: .leading, spacing: 2) {
      if let server, !runs.isEmpty || !tasks.isEmpty {
        CardHeading("Automations") {
          Button("Manage Scheduled Tasks", systemImage: "slider.horizontal.3") { model.destination = .page(.workflows) }.help("Manage scheduled tasks")
        }
        ForEach(runs) { run in row(run, on: server, feed: feed) }
        ForEach(tasks) { task in row(task, on: server, feed: feed) }
      }
    }
    .task(id: Automations.followKey(model)) { Automations.shared.follow(model) }
    .task(id: "\(feed.revision) \(feed.workflows == .ready)") { await load(feed) }
  }

  private func load(_ feed: Feed) async {
    guard feed.workflows == .ready, let server, server.status == .online, let connection = server.connection else { return }
    var found: [WorkflowRun] = []
    var asked: [WorkflowQuestion] = []
    do {
      let about = try await connection.call("workflows.about", ["subject": .string(thread.id)], limit: .seconds(20))
      found = (about["runs"]?.array ?? []).compactMap(WorkflowRun.init)
      asked = (about["questions"]?.array ?? []).compactMap(WorkflowQuestion.init)
      if isStep {
        // The run this thread is a step of does not list the thread as something it is about.
        let family = try await connection.call("orchestration.getThreadFamily", ["threadId": .string(thread.id)], limit: .seconds(20))
        let row = family["threads"]?.array?.first { $0["id"]?.string == thread.id }
        if let id = row?["workflowRun"]?["runId"]?.string, !found.contains(where: { $0.id == id }) {
          let detail = RunDetail(try await connection.call("workflows.get", ["runId": .string(id)], limit: .seconds(20)))
          if let detail {
            found.insert(detail.run, at: 0)
            asked += detail.questions
          }
        }
      }
    } catch { return }
    if !Task.isCancelled { (runs, questions) = (found, asked) }
  }

  private func row(_ run: WorkflowRun, on server: Server, feed: Feed) -> some View {
    let live = feed.snapshot.runs.first { $0.id == run.id } ?? run
    let node = RunNode(run: live, questions: questions.filter { $0.runId == run.id })
    let state = RunState(node)
    return Button {
      PageState.shared.show(run: run.id, on: server.id, model: model)
    } label: {
      HStack(spacing: 8) {
        Label(live.title, systemImage: Page.workflows.symbol).lineLimit(1)
        Spacer(minLength: 6)
        Text(state.word).font(.callout).foregroundStyle(state.tone.style).fixedSize()
      }
    }
    .buttonStyle(CardButtonStyle()).labelStyle(CardLabelStyle())
    .help("\(live.workflow): \(node.now)")
    .accessibilityLabel("Workflow run \(live.title), \(state.word)")
  }

  private func row(_ task: ScheduledTask, on server: Server, feed: Feed) -> some View {
    HStack(spacing: 6) {
      edit(task, on: server, feed: feed)
      if !task.schedule.isWebhook {
        Button("Run Now", systemImage: "play.fill") { Task { await Automations.shared.runNow(task, on: server, model: model) } }
          .labelStyle(.iconOnly).buttonStyle(.borderless).imageScale(.small)
          .disabled(server.status != .online || task.status == "running").help("Run now")
      }
      Toggle("Enabled", isOn: .init(get: { task.enabled }, set: { on in Task { await Automations.shared.setEnabled(task, on, on: server, model: model) } }))
        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
        .disabled(server.status != .online).help(task.enabled ? "Pause" : "Resume")
        .accessibilityLabel("\(task.title), on")
    }
    .padding(.trailing, 8)
  }

  /// How the last run went.
  private static func color(_ status: String) -> Color {
    switch status {
    case "running": .blue
    case "queued": .orange
    case "succeeded": .green
    case "failed": .red
    default: .secondary
    }
  }

  private func edit(_ task: ScheduledTask, on server: Server, feed: Feed) -> some View {
    Button {
      PageState.shared.edit(task, on: server, model: model)
    } label: {
      HStack(spacing: 8) {
        Label {
          VStack(alignment: .leading, spacing: 1) {
            Text(task.title).lineLimit(1)
            Text(ScheduleWords.line(task, timeZone: feed.timeZone)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        } icon: {
          Image(systemName: "clock.arrow.circlepath").overlay(alignment: .topTrailing) {
            if task.status != "never" { Circle().fill(Self.color(task.status)).frame(width: 6, height: 6).offset(x: 2, y: -1) }
          }
        }
        Spacer(minLength: 0)
      }
    }
    .buttonStyle(CardButtonStyle()).labelStyle(CardLabelStyle())
    .disabled(server.status != .online || !task.schedule.isKnown)
    .help("Edit the scheduled task")
    .accessibilityValue(ScheduleWords.status(task.status) ?? "")
    .contextMenu {
      Button("Edit…") { PageState.shared.edit(task, on: server, model: model) }.disabled(server.status != .online || !task.schedule.isKnown)
      if !task.schedule.isWebhook {
        Button("Run Now") { Task { await Automations.shared.runNow(task, on: server, model: model) } }
          .disabled(server.status != .online || task.status == "running")
      }
      Button(task.enabled ? "Pause" : "Resume") {
        Task { await Automations.shared.setEnabled(task, !task.enabled, on: server, model: model) }
      }
      .disabled(server.status != .online)
    }
  }
}
