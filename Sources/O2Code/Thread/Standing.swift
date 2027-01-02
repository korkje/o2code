import O2Core
import SwiftUI
import T3Kit

/// How the thread stands right now, in a quiet line or two over the message box: a Stop that takes its time, what
/// still runs in the background, and the goal.
struct StandingLines: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadModel
  @State private var stopAsked: Date?
  @State private var isForcing = false
  @State private var showsGoal = false
  @State private var showsTasks = false

  private var server: Server? { model.server(thread.id.server) }
  private var summary: ThreadSummary? { thread.made ?? server?.shell.threads[thread.id.id] }

  var body: some View {
    let stopping = thread.detail.stopping
    let isWorking = thread.detail.activeRun != nil
    // The server leaves out what belongs to the turn that runs, which the rows above tell.
    let background = summary?.background ?? []
    let forPerson = background.filter(\.needsPerson), others = background.filter { !$0.needsPerson }
    let goal = summary?.goal
    VStack(alignment: .leading, spacing: 6) {
      if let stopping { stop(stopping) }
      if !forPerson.isEmpty { tasks(forPerson, title: "Waiting on you · \(LeftRunning.list(forPerson))", symbol: "person.crop.circle.badge.exclamationmark", isBlue: true, canStop: others.isEmpty && stopping == nil && !isWorking) }
      if !others.isEmpty { tasks(others, title: LeftRunning.title(others), symbol: others.allSatisfy { $0.kind != "subagent" } ? "terminal" : "person.2", isBlue: false, canStop: stopping == nil && !isWorking) }
      if let goal { line(goal, isWorking: isWorking) }
      if let summary { shelfLine(summary) }
    }
    .padding(.horizontal, 14).padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .font(.callout).buttonStyle(.link)
    .glassEffect(.regular, in: .rect(cornerRadius: 16))
    .onChange(of: background.map(\.id)) { stopAsked = nil }
  }

  /// False where there is nothing to say, so the lines above the box keep no gap for it.
  static func isNeeded(_ thread: ThreadModel, _ summary: ThreadSummary?) -> Bool {
    let summary = thread.made ?? summary
    return summary?.goal != nil || summary.map { [.snoozed, .settled].contains($0.shelf(at: .now)) } == true || thread.detail.stopping != nil || summary?.background.isEmpty == false
  }

  /// Where the thread was put, with the way back. Writing to it brings it back as well.
  @ViewBuilder private func shelfLine(_ summary: ThreadSummary) -> some View {
    switch summary.shelf(at: .now) {
    case .snoozed:
      row("clock", .secondary, summary.snoozedUntil.map { "Snoozed until \($0.formatted(Calendar.current.isDateInToday($0) ? .dateTime.hour().minute() : .dateTime.weekday().day().month().hour().minute()))" } ?? "Snoozed") {
        Button("Wake Now") { model.wake([summary.ref]) }
      }
    case .settled:
      row("checkmark.circle", .secondary, summary.settledAt.map { "Settled \($0.formatted(.relative(presentation: .named)))" } ?? "Settled") {
        if summary.isSettled { Button("Move Back to Active") { model.toggleSettled([summary.ref]) } }
      }
    default: EmptyView()
    }
  }

  private func row(_ symbol: String, _ tint: some ShapeStyle, _ title: String, code: String? = nil, detail: String? = nil, @ViewBuilder actions: () -> some View) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: symbol).foregroundStyle(tint).frame(width: 18).accessibilityHidden(true)
      (code.map { Text("\(title) · \(Text($0).monospaced())") } ?? Text(title)).lineLimit(1).truncationMode(.tail).layoutPriority(1).help(code ?? title)
      if let detail { Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail) }
      Spacer(minLength: 8)
      actions().fixedSize()
    }
  }

  private func clock(_ since: Date?) -> some View {
    TimelineView(.periodic(from: since ?? .now, by: 1)) { context in
      if let since { Text(Transcript.format(duration: context.date.timeIntervalSince(since))).monospacedDigit().foregroundStyle(.secondary) }
    }
  }

  // MARK: Stop

  private func stop(_ stopping: Stopping) -> some View {
    row(
      stopping.isUnanswered ? "exclamationmark.triangle.fill" : "stop.circle", stopping.isUnanswered ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary),
      stopping.isUnanswered ? "The agent does not answer to Stop" : "Stopping…", detail: stopping.isUnanswered ? "It may be short on memory." : nil
    ) {
      clock(stopping.since)
      if stopping.isUnanswered, server?.capabilities["threadForceStop"]?.bool == true || thread.made != nil {
        Button(isForcing ? "Forcing…" : "Force Stop") { force(stopping) }.disabled(isForcing).help("Ends the agent’s processes")
      }
    }
  }

  private func force(_ stopping: Stopping) {
    isForcing = true
    Task {
      await model.deliver(Command.forceStop(threadId: thread.id.id, runId: stopping.runId), to: server)
      isForcing = false
    }
  }

  // MARK: Background work

  /// A Stop ends the turn that runs, and only without one what is in the background.
  private func tasks(_ tasks: [LeftRunning], title: String, symbol: String, isBlue: Bool, canStop: Bool) -> some View {
    let command = tasks.count == 1 && tasks[0].kind == "command" && !isBlue ? tasks[0].words : nil
    return row(symbol, isBlue ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary), command == nil ? title : LeftRunning.verb(tasks), code: command, detail: tasks.count > 1 && !isBlue ? LeftRunning.list(tasks) : nil) {
      if tasks.count == 1, let since = thread.detail.started(tasks[0]) { clock(since) }
      // The provider gives up on a Stop after ten seconds.
      let isStopping = stopAsked.map { $0.timeIntervalSinceNow > -10 } ?? false
      if tasks.count == 1, let child = tasks[0].threadId {
        Button("Open") { model.show(.thread(child, title: tasks[0].label)) }
      } else if tasks.count > 1 || (tasks[0].words?.count ?? 0) > 60 {
        Button("Details") { showsTasks = true }.popover(isPresented: $showsTasks) { list(tasks) }
      }
      if canStop {
        Button(isStopping ? "Stopping…" : "Stop") { stopAsked = .now; model.run(.stop(threadId: thread.id.id), on: server) }
          .disabled(isStopping).help("Stop what runs in the background")
          .task(id: stopAsked) {
            guard stopAsked != nil else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { stopAsked = nil }
          }
      }
    }
  }

  private func list(_ tasks: [LeftRunning]) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(tasks) { task in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Image(systemName: task.kind == "subagent" ? "person.2" : task.kind == "monitor" ? "eye" : "terminal").foregroundStyle(.secondary).frame(width: 18)
          Text(task.label).font(task.kind == "command" ? .callout.monospaced() : .callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 8)
          if let child = task.threadId { Button("Open") { showsTasks = false; model.show(.thread(child, title: task.label)) }.buttonStyle(.link) }
        }
      }
    }
    .padding(16).frame(width: 380)
  }

  // MARK: Goal

  private func line(_ goal: Goal, isWorking: Bool) -> some View {
    let driver = summary.flatMap { summary in server?.providers.first { $0["instanceId"]?.string == summary.model?.agentId }?["driver"]?.string }
    return row("target", .secondary, [goal.title(isWorking: isWorking), goal.usage].compactMap(\.self).joined(separator: " · "), detail: goal.objective) {
      Button("Show") { showsGoal = true }
        .popover(isPresented: $showsGoal) {
          ScrollView { Text(goal.objective).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16) }
            .scrollBounceBehavior(.basedOnSize).frame(width: 360).frame(maxHeight: 320).fixedSize(horizontal: false, vertical: true)
        }
      if goal.canResume(driver: driver, isBusy: isWorking) { Button("Resume") { tell("/goal resume") } }
      if goal.canClear(driver: driver) { Button("Clear") { tell("/goal clear") } }
    }
  }

  private func tell(_ text: String) { model.run(.send(threadId: thread.id.id, text: text, delivery: .auto), on: server) }
}
