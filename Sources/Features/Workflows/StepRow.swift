import O2Core
import SwiftUI
import T3Kit

/// What a step says in the list: what it is doing, else what came of it.
struct StepWords: Equatable {
  var verb: String?
  var aside: String?

  /// `agent` is the state of the step's thread while it runs, `session` this Mac's own on the server.
  init(_ beat: Beat, child: RunNode?, asks: Bool, agent: ThreadSummary.Status?, now: Date, session: String? = nil) {
    if beat.status == "failed" {
      aside = Wording.oneLine(beat.detail ?? "failed")
      return
    }
    if beat.isRunning {
      verb =
        switch beat.kind {
        case "agent":
          Self.needs(agent) ?? "working"
        // Without its question it was just answered, and the step is about to say so.
        case "ask": asks ? "Asks you" : nil
        case "sleep": Self.wakes(beat, now: now)
        case "wait": "waiting"
        case "queue": Self.queued(beat)
        case "run": child?.now ?? "running"
        default: "running"
        }
      return
    }
    aside =
      switch beat.kind {
      case "agent": AgentSummary(result: beat.result, said: beat.said).said.map(Wording.oneLine)
      case "ask":
        if let answer = Answer(beat.result) {
          "\(answer.said(to: session)) \(answer.choice)"
        } else if let withdrawal = Answer.withdrawal(beat.result) {
          "withdrawn by \(withdrawal.by)"
        } else {
          "nobody answered"
        }
      case "run": child?.now
      case "step": ResultLine.all(of: beat.result).first.map { line in line.label.map { "\($0): \(line.value)" } ?? line.value }
      default: nil
      }
  }

  /// An agent's own approval or question needs a person as much as the workflow's does.
  static func needs(_ agent: ThreadSummary.Status?) -> String? {
    switch agent {
    case .question: "Asks you"
    case .approval: "waits for your approval"
    default: nil
    }
  }

  static func wakes(_ beat: Beat, now: Date) -> String {
    guard let at = beat.detail.flatMap(JSON.parseDate), at > now else { return "about to wake" }
    return "wakes in \(Wording.duration(at.timeIntervalSince(now).rounded(.down)))"
  }

  static func queued(_ beat: Beat) -> String {
    guard let ahead = beat.ahead, ahead > 0 else { return "queued, next in line" }
    return "queued, \(ahead) ahead"
  }
}

struct StepRow: View {
  @Environment(AppModel.self) private var model
  let server: Server
  let beat: Beat
  let child: RunNode?
  /// Its question is open.
  let asks: Bool
  let now: Date
  @Binding var isOpen: Bool
  let openThread: (String) -> Void

  private var thread: ThreadSummary? {
    let owner = beat.environmentId.flatMap { id in model.servers.first { $0.environmentId == id } } ?? server
    return beat.threadId.flatMap { owner.shell.threads[$0] }
  }

  private var session: String? { Automations.shared.feed(server.id).sessionId }

  private var elapsed: TimeInterval {
    let seconds = beat.end.timeIntervalSince(beat.start)
    return beat.isRunning ? seconds.rounded(.down) : seconds
  }

  var body: some View {
    let words = StepWords(beat, child: child, asks: asks, agent: beat.isRunning ? thread?.status : nil, now: now, session: session)
    let needsYou = beat.isRunning && (asks || beat.kind == "ask" || StepWords.needs(thread?.status) != nil && beat.kind == "agent")
    DisclosureRow(isOpen: $isOpen) {
      mark(needsYou: needsYou).frame(width: 18)
      Text(beat.childRun?.title ?? beat.name).fontWeight(.medium).lineLimit(1).layoutPriority(1)
      if let verb = words.verb {
        Text(verb).font(.callout).lineLimit(1)
          .foregroundStyle(needsYou ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
      }
      // The open step shows the same thing in full below.
      if let aside = words.aside, !isOpen {
        Text(aside).font(.callout).lineLimit(1).truncationMode(.tail)
          .foregroundStyle(beat.status == "failed" ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
      }
      Spacer(minLength: 8)
      Text(Wording.stepTime(elapsed)).font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
    } content: {
      expanded
    }
    .accessibilityLabel("\(beat.childRun?.title ?? beat.name), \(beat.status)")
  }

  @ViewBuilder private func mark(needsYou: Bool) -> some View {
    if beat.status == "failed" {
      Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
    } else if needsYou {
      Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange)
    } else if beat.isRunning, beat.kind == "sleep" {
      Image(systemName: "moon").foregroundStyle(.secondary)
    } else if beat.isRunning, beat.kind == "wait" || beat.kind == "queue" {
      Image(systemName: "hourglass").foregroundStyle(.secondary)
    } else if beat.isRunning {
      ProgressView().controlSize(.small)
    } else {
      Image(systemName: symbol).foregroundStyle(.secondary)
    }
  }

  private var symbol: String {
    switch beat.kind {
    case "agent": "sparkles"
    case "ask": "person.crop.circle.badge.checkmark"
    case "run": Page.workflows.symbol
    case "sleep": "moon"
    case "wait", "queue": "hourglass"
    default: "checkmark.circle"
    }
  }

  @ViewBuilder private var expanded: some View {
    let length = Wording.duration(elapsed)
    let tries = beat.attempts > 1 ? " · \(RunView.nth(beat.attempts)) try" : ""
    switch beat.kind {
    case "agent": agent(length: length, tries: tries)
    case "ask": ask(length: length)
    case "sleep":
      Text(beat.isRunning ? StepWords.wakes(beat, now: now) : "slept \(length)").foregroundStyle(.secondary)
    case "wait":
      Text(beat.isRunning ? "\(length) so far" : "waited \(length)").foregroundStyle(.secondary)
    case "queue":
      Text(beat.isRunning ? "\(StepWords.queued(beat)) · \(length)" : "queued · \(length)").foregroundStyle(.secondary)
    case "run":
      if let run = beat.childRun {
        HStack {
          Text(child.map { "\($0.run.workflow) · \($0.now)" } ?? "\(run.workflow) · \(length)").foregroundStyle(.secondary)
          Spacer()
          if let child { StateLabel(state: RunState(child)) }
          Button("Open Run") { PageState.shared.runId = run.id }
        }
      }
    default:
      if beat.isRunning {
        Text("running for \(length)\(tries)").foregroundStyle(.secondary)
      } else {
        Text("\(beat.status == "failed" ? "failed · " : "")\(length)\(tries)").font(.callout).foregroundStyle(.secondary)
        if beat.status == "failed", let detail = beat.detail { Text(detail).foregroundStyle(.red).textSelection(.enabled) }
        ResultView(lines: ResultLine.all(of: beat.result))
      }
    }
  }

  @ViewBuilder private func agent(length: String, tries: String) -> some View {
    let summary = AgentSummary(result: beat.result, said: beat.said)
    let chosen = thread?.model
    let owner = beat.environmentId.flatMap { id in model.servers.first { $0.environmentId == id } } ?? server
    let name = chosen.map { choice in owner.agent(choice.agentId)?.models.first { $0.id == choice.model }?.name ?? choice.model }
    let state = beat.isRunning ? StepWords.needs(thread?.status) ?? "working" : nil
    let elsewhere = beat.environmentId.map { $0 != server.environmentId } == true ? "on \(owner.name)" : nil
    HStack(alignment: .firstTextBaseline) {
      Text("\([name, state, length, elsewhere].compactMap(\.self).joined(separator: " · "))\(tries)")
        .font(.callout).foregroundStyle(.secondary)
      Spacer()
      if let id = beat.threadId {
        Button(beat.isRunning ? "Watch Live" : "Transcript", systemImage: "arrow.up.forward") { openThread(id) }
          .help("Open the agent’s thread")
      }
    }
    if beat.status == "failed", let detail = beat.detail {
      Label(detail, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled)
    }
    if let said = summary.said { Said(text: said) }
    if !summary.facts.isEmpty {
      ResultView(lines: summary.facts.map { ResultLine(label: $0.label, value: $0.value) }).font(.callout)
    }
  }

  @ViewBuilder private func ask(length: String) -> some View {
    if beat.isRunning {
      Text(asks ? "Answer above · \(length)" : "Answered · \(length)").foregroundStyle(.secondary)
    } else if let answer = Answer(beat.result) {
      Text("\(answer.said(to: session)) **\(answer.choice)**\(answer.reason.map { ": \($0)" } ?? ".")").textSelection(.enabled)
      if let at = answer.answeredAt { Text("answered \(Wording.ago(at, now: now))").font(.caption).foregroundStyle(.secondary) }
    } else if let withdrawal = Answer.withdrawal(beat.result) {
      Text("Withdrawn by \(withdrawal.by)\(withdrawal.reason.map { ": \($0)" } ?? ".")")
      Text(length).font(.caption).foregroundStyle(.secondary)
    } else {
      Text("nobody answered · \(length)").foregroundStyle(.secondary)
    }
  }
}

/// What an agent said, its start first when it is long.
struct Said: View {
  let text: String
  @State private var showsAll = false

  var body: some View {
    let start = Wording.saidStart(text, limit: 320)
    VStack(alignment: .leading, spacing: 4) {
      Prose(text: showsAll ? text : start ?? text)
      if start != nil {
        Button(showsAll ? "Show Less" : "Show More") { showsAll.toggle() }.buttonStyle(.link)
      }
    }
  }
}

/// Markdown as far as running text goes: emphasis, code and links, with headings set in bold.
struct Prose: View {
  @Environment(AppModel.self) private var model
  let text: String

  var body: some View {
    // Headings and list marks are the two block shapes agents write that would otherwise show as typed.
    let plain = text.replacing(/(?m)^ {0,3}#{1,6}[ \t]+(.+)$/) { "**\($0.output.1)**" }
      .replacing(/(?m)^([ \t]*)[-*+][ \t]+/) { "\($0.output.1)• " }
    let styled = try? AttributedString(
      markdown: plain, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible))
    Text(styled ?? AttributedString(text))
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .environment(\.openURL, OpenURLAction { model.open(link: $0); return .handled })
  }
}
