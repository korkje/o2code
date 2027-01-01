import O2Core
import SwiftUI
import T3Kit

/// One run: what it asks, why it stopped, and its steps as they go.
struct RunView: View {
  @Environment(AppModel.self) private var model
  let server: Server
  let feed: Feed
  let runId: String
  /// The run in the server's list. An old one from a link is only known from its own reading.
  let node: RunNode?
  let parent: WorkflowRun?
  let back: (() -> Void)?
  @State private var detail: RunDetail?
  @State private var failure: String?
  /// Steps opened or closed by hand. The others follow where the run is.
  @State private var opened: [String: Bool] = [:]
  @State private var isBusy = false

  private var shown: RunNode? { node ?? detail.map { RunNode(run: $0.run, questions: $0.questions) } }

  /// Steps do not move a run's `updatedAt`, so one under way is read again on any change.
  private var key: String {
    let change = node.map { $0.run.endedAt == nil ? "\(feed.revision)" : $0.run.updatedAt } ?? "\(feed.revision)"
    return "\(change) \(server.status == .online)"
  }

  var body: some View {
    ScrollView {
      Group {
        if let shown {
          if shown.run.endedAt == nil {
            TimelineView(.periodic(from: .now, by: 1)) { context in content(shown, now: context.date) }
          } else {
            content(shown, now: .now)
          }
        } else if let failure {
          VStack(alignment: .leading, spacing: 8) {
            backButton
            ContentUnavailableView("This Run Is Not Here", systemImage: "questionmark.circle", description: Text(failure))
          }
        } else {
          ProgressView("Loading the run…").frame(maxWidth: .infinity).padding(.top, 60)
        }
      }
      .padding(20)
      .frame(maxWidth: 760, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .task(id: key) { await load() }
  }

  private func load() async {
    guard server.status == .online, let connection = server.connection else { return }
    do {
      let value = try await connection.call("workflows.get", ["runId": .string(runId)], limit: .seconds(30))
      guard let read = RunDetail(value) else { return failure = "The server sent nothing to show for this run." }
      (detail, failure) = (read, nil)
    } catch ConnectionError.closed {
      // The next connection reads it again.
    } catch is CancellationError {
    } catch {
      failure = error.localizedDescription
    }
  }

  @ViewBuilder private var backButton: some View {
    if let back {
      Button("Runs", systemImage: "chevron.backward", action: back).buttonStyle(.link)
    }
  }

  private func content(_ node: RunNode, now: Date) -> some View {
    let run = node.run
    let clock = run.endedAt.flatMap(JSON.parseDate) ?? now
    let steps = detail?.steps
    let feedRows = steps.map { Timeline.feed(Timeline.rows(run: run, steps: $0, children: node.invoked(with: detail?.children ?? []), now: clock)) }
    let pausedAt = feedRows.flatMap { Timeline.pausedBeat($0, status: run.status) }
    let focus = feedRows.flatMap {
      Timeline.focus($0, status: run.status, ended: run.endedAt != nil, questions: node.questions.map(\.name))
    }
    return VStack(alignment: .leading, spacing: 16) {
      header(node, now: now)
      // A question is answerable without its step history, and read at full width.
      ForEach(node.questions) { question in
        QuestionCard(server: server, question: question, node: node, feed: feed).id("\(question.id) \(question.askedAt)")
      }
      if run.status == .paused { pause(run, at: pausedAt, kept: steps?.contains { $0.status == "completed" } == true, now: now) }
      if let failure { Label(failure, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red) }
      if let feedRows {
        stepList(node, feedRows, focus: focus, now: clock)
      } else if failure == nil {
        ProgressView("Loading steps…").controlSize(.small)
      }
      if run.endedAt != nil { ending(run) }
    }
  }

  // MARK: Header

  private func header(_ node: RunNode, now: Date) -> some View {
    let run = node.run
    let state = RunState(node)
    let started = JSON.parseDate(run.startedAt)
    let ended = run.endedAt.flatMap(JSON.parseDate) ?? now
    let took = started.map { ended.timeIntervalSince($0).rounded(.down) } ?? 0
    var facts = [run.workflow, "started \(Wording.ago(run.startedAt, now: now))"]
    if run.status != .paused { facts.append(run.endedAt == nil ? "\(Wording.duration(took)) so far" : "took \(Wording.duration(took))") }
    if run.retired { facts.append("its version is no longer registered") }
    return VStack(alignment: .leading, spacing: 6) {
      backButton
      if let parent {
        Button("Part of \(parent.title)") { PageState.shared.runId = parent.id }.buttonStyle(.link).font(.callout)
      }
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Text(run.title).font(.title2.weight(.semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 8)
        StateLabel(state: state).fontWeight(.medium)
        if run.endedAt == nil {
          Button("Stop", systemImage: "stop.fill") { PageState.shared.stopping = (server.id, run) }
            .disabled(server.status != .online)
            .help("Cancel this run")
        }
      }
      Text(facts.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
      if !run.tags.isEmpty {
        Text(run.tags.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).accessibilityLabel("Tags: \(run.tags.joined(separator: ", "))")
      }
      references
    }
  }

  @ViewBuilder private var references: some View {
    let touched = detail?.references ?? []
    if !touched.isEmpty {
      // What the run touched: a thread opens beside it, a web address in the browser.
      ScrollView(.horizontal) {
        HStack(spacing: 8) {
          ForEach(touched, id: \.self) { reference in
            if let thread = reference.threadId {
              Button(reference.label, systemImage: "bubble.left.and.bubble.right") { open(thread, environment: nil) }
            } else if let url = reference.web {
              Button(reference.label, systemImage: "arrow.up.forward.square") { model.open(link: url) }.help(url.absoluteString)
            } else {
              Text(reference.label).font(.callout).foregroundStyle(.secondary)
            }
          }
        }
        .controlSize(.small)
      }
      .scrollIndicators(.never)
      .accessibilityLabel("What the run touched")
    }
  }

  // MARK: Paused

  private func pause(_ run: WorkflowRun, at beat: Beat?, kept: Bool, now: Date) -> some View {
    let resumes = run.resumesAt.flatMap(JSON.parseDate)
    let next =
      run.retired
      ? "cannot go on until its workflow version is registered again"
      : resumes.map { $0 > now ? "tries again by itself in \(Wording.duration($0.timeIntervalSince(now).rounded(.down)))" : "about to try again by itself" }
        ?? "waits for you to resume it"
    let attempts = beat?.attempts ?? run.pauses
    let reason = beat?.detail ?? run.detail
    let tries = attempts > 0 ? "\(Self.nth(attempts)) try · " : ""
    return GroupBox {
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .firstTextBaseline) {
          Label(beat.map { "Paused at \($0.name)" } ?? "Paused", systemImage: "exclamationmark.circle.fill")
            .font(.headline).foregroundStyle(.red)
          Spacer(minLength: 8)
          Button("Resume") {
            isBusy = true
            Task {
              await Automations.shared.resume(run.id, on: server, model: model)
              isBusy = false
            }
          }
          .buttonStyle(.borderedProminent)
          .disabled(isBusy || run.retired || server.status != .online)
        }
        Text("\(tries)\(Wording.ago(run.updatedAt, now: now)) · \(next)").font(.callout).foregroundStyle(.secondary)
        if let reason { Text(reason).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        if kept { Text("Only the failed step runs again; what finished before it is kept.").font(.caption).foregroundStyle(.secondary) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Why it paused")
  }

  static func nth(_ count: Int) -> String {
    let suffix = (11...13).contains(count % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][count % 10] ?? "th"
    return "\(count)\(suffix)"
  }

  // MARK: Steps

  @ViewBuilder private func stepList(_ node: RunNode, _ rows: [FeedRow], focus: String?, now: Date) -> some View {
    if rows.isEmpty {
      // A run that is over says how it ended below, so "yet" would promise more.
      if node.run.status != .paused && node.run.endedAt == nil { Text("Nothing yet.").foregroundStyle(.secondary) }
    } else {
      VStack(alignment: .leading, spacing: 0) {
        Text("Steps").font(.headline).padding(.bottom, 6)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          Divider()
          switch row {
          case .quick(let steps): QuickRow(steps: steps)
          case .beat(let beat): step(beat, node, focus: focus, now: now)
          case .together(let beats):
            Text("\(beats.count) in parallel").font(.caption).foregroundStyle(.secondary).padding(.top, 6)
            VStack(alignment: .leading, spacing: 0) {
              ForEach(beats, id: \.name) { step($0, node, focus: focus, now: now) }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2).padding(.vertical, 6) }
          }
        }
        Divider()
      }
    }
  }

  private func step(_ beat: Beat, _ node: RunNode, focus: String?, now: Date) -> some View {
    let name = "step:\(beat.name)"
    let isOpen = Binding(get: { opened[name] ?? (focus == name) }, set: { opened[name] = $0 })
    let child = node.children.first { $0.id == beat.childRun?.id }
    let asks = node.questions.contains { $0.name == beat.name }
    return StepRow(
      server: server, beat: beat, child: child, asks: asks, now: now, isOpen: isOpen,
      openThread: { open($0, environment: beat.environmentId) })
  }

  private func ending(_ run: WorkflowRun) -> some View {
    let word =
      switch run.status {
      case .completed: "Finished"
      case .stopped: "Stopped"
      case .skipped: "Skipped"
      case .cancelled: "Cancelled"
      default: "Ended"
      }
    // A list sends a large result cut short; the run's own reading has all of it.
    let lines = ResultLine.all(of: detail?.run.result ?? run.result)
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Label(word, systemImage: run.status == .completed ? "checkmark.circle.fill" : "stop.circle")
          .font(.headline).foregroundStyle(run.status == .completed ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
        Spacer()
        Text(Wording.ago(run.endedAt ?? run.updatedAt)).font(.callout).foregroundStyle(.secondary)
      }
      if run.status != .completed, let detail = run.detail { Text(detail).textSelection(.enabled) }
      ResultView(lines: lines)
    }
  }

  private func open(_ threadId: String, environment: String?) {
    Threads.open(threadId, environment: environment, from: server, model: model, beside: true)
  }
}

/// Opening the thread of a step, which may be on another server.
enum Threads {
  static func open(_ threadId: String, environment: String?, from server: Server, model: AppModel, beside: Bool = false) {
    var target = server
    if let environment, environment != server.environmentId {
      guard let other = model.servers.first(where: { $0.environmentId == environment }) else {
        model.problem = "This thread is on a server that is not connected."
        return
      }
      target = other
    }
    guard let thread = target.shell.threads[threadId] else {
      model.problem = "This thread is not on \(target.name) anymore."
      return
    }
    // Beside the run, which stays in view.
    if beside { model.show(.thread(threadId, title: thread.title)) } else { model.destination = .thread(thread.ref) }
  }
}

struct ResultView: View {
  let lines: [ResultLine]

  var body: some View {
    if lines.count == 1, lines[0].label == nil {
      Text(lines[0].value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    } else if !lines.isEmpty {
      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          GridRow {
            Text(line.label ?? "").foregroundStyle(.secondary)
            Text(line.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }
  }
}

/// Steps too quick to stand alone, folded into one line.
private struct QuickRow: View {
  let steps: [WorkflowStep]
  @State private var isOpen = false

  var body: some View {
    DisclosureRow(isOpen: $isOpen) {
      Image(systemName: "bolt").foregroundStyle(.secondary).frame(width: 18)
      Text(steps.count == 1 ? steps[0].name : "\(steps.count) quick steps").foregroundStyle(.secondary)
      if steps.count > 1 {
        Text(steps.map(\.name).joined(separator: ", ")).font(.callout).foregroundStyle(.tertiary).lineLimit(1)
      }
      Spacer(minLength: 8)
    } content: {
      ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
        VStack(alignment: .leading, spacing: 4) {
          if steps.count > 1 { Text(step.name).font(.callout.weight(.medium)) }
          ResultView(lines: ResultLine.all(of: step.result)).font(.callout)
        }
      }
    }
  }
}

/// A row of the steps that opens to show more.
struct DisclosureRow<Label: View, Content: View>: View {
  @Binding var isOpen: Bool
  @ViewBuilder let label: Label
  @ViewBuilder let content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(Motion.fold) { isOpen.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary).rotationEffect(.degrees(isOpen ? 90 : 0))
            .frame(width: 10).accessibilityHidden(true)
          label
        }
        .padding(.vertical, 8).contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
      if isOpen {
        VStack(alignment: .leading, spacing: 8) { content }.padding(.leading, 44).padding(.bottom, 10)
      }
    }
  }
}
