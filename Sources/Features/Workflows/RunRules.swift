import Foundation
import T3Kit

// How T3 words and orders runs (packages/client-runtime/src/workflows.ts).

/// What a question shows. `request` is whatever the workflow handed `ask`, so a part that is missing
/// or of another shape is left out.
struct QuestionView: Equatable {
  struct Choice: Equatable {
    var value: String
    /// What picking it does.
    var description: String?
    /// The server refuses it without a reason.
    var requireReason = false
  }

  struct Link: Equatable {
    var label: String
    var url: String
  }

  var title: String
  var choices: [Choice]
  var body: String?
  var links: [Link]

  init(title: String, choices: [Choice] = [], body: String? = nil, links: [Link] = []) {
    (self.title, self.choices, self.body, self.links) = (title, choices, body, links)
  }

  init(_ question: WorkflowQuestion) {
    let request = question.request
    let details = request["choiceDetails"]?.array ?? []
    title = Self.text(request["title"]) ?? question.name
    choices = (request["choices"]?.array ?? []).compactMap(\.string).map { value in
      let detail = details.first { $0["value"]?.string == value }
      return Choice(value: value, description: Self.text(detail?["description"]), requireReason: detail?["requireReason"]?.bool == true)
    }
    body = Self.text(request["data"]?["body"])
    links = (request["links"]?.array ?? []).compactMap { link in
      guard let label = Self.text(link["label"]), let url = link["url"]?.string, Self.webAddress(url) != nil else { return nil }
      return Link(label: label, url: url)
    }
  }

  static func text(_ value: JSON?) -> String? {
    value?.string.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
  }

  /// Only an address that opens in a browser.
  static func webAddress(_ text: String) -> URL? {
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host() != nil else { return nil }
    return url
  }
}

/// A run with the runs it invoked and the questions open on it.
struct RunNode: Equatable, Identifiable {
  var run: WorkflowRun
  /// In the order they started.
  var children: [RunNode] = []
  var questions: [WorkflowQuestion] = []

  var id: String { run.id }

  /// A question is open or the run is paused, itself or below it.
  var needsPerson: Bool { !questions.isEmpty || run.status == .paused || children.contains(where: \.needsPerson) }

  /// This run and every one below it, parents first.
  var flat: [RunNode] { [self] + children.flatMap(\.flat) }

  /// Whether this run is of the workflow or invoked one that is.
  func involves(_ workflow: String) -> Bool { run.workflow == workflow || children.contains { $0.involves(workflow) } }
}

enum RunTab: String, CaseIterable {
  case needsYou, running, all

  var title: String {
    switch self {
    case .needsYou: "Needs You"
    case .running: "Running"
    case .all: "All"
    }
  }
}

/// What waits on a person first, then each workflow with its runs.
struct RunGroups {
  struct Section {
    var name: String
    var active: [RunNode]
    var finished: [RunNode]
    var neverRan: Bool
  }

  var needsYou: [RunNode] = []
  /// Every workflow there is, busiest first.
  var sections: [Section] = []

  init(workflows: [WorkflowSummary], runs: [WorkflowRun], questions: [WorkflowQuestion]) {
    let listed = Set(runs.map(\.id))
    var childrenOf: [String: [WorkflowRun]] = [:]
    var roots: [WorkflowRun] = []
    for run in runs {
      if let parent = run.parentRunId, listed.contains(parent) { childrenOf[parent, default: []].append(run) } else { roots.append(run) }
    }
    let asked = Dictionary(grouping: questions, by: \.runId)
    func node(_ run: WorkflowRun) -> RunNode {
      RunNode(run: run, children: (childrenOf[run.id] ?? []).sorted { $0.startedAt < $1.startedAt }.map(node), questions: asked[run.id] ?? [])
    }
    var active: [String: [RunNode]] = [:]
    var finished: [String: [RunNode]] = [:]
    for root in roots.map(node) {
      if root.needsPerson {
        needsYou.append(root)
      } else if root.run.endedAt == nil {
        active[root.run.workflow, default: []].append(root)
      } else {
        finished[root.run.workflow, default: []].append(root)
      }
    }
    let ran = Set(runs.map(\.workflow))
    let names = Set(workflows.map(\.name)).union(ran).union(active.keys).union(finished.keys)
    func rank(_ name: String) -> Int { active[name] != nil ? 0 : finished[name] != nil ? 1 : 2 }
    sections = names.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0.localizedCompare($1) == .orderedAscending }
      .map { Section(name: $0, active: active[$0] ?? [], finished: finished[$0] ?? [], neverRan: !ran.contains($0)) }
  }

  /// Every run, in the order it is listed.
  var everyNode: [RunNode] { (needsYou + sections.flatMap { $0.active + $0.finished }).flatMap(\.flat) }

  /// Whole pieces of work, newest change first.
  func list(_ tab: RunTab) -> [RunNode] {
    func byChange(_ nodes: [RunNode]) -> [RunNode] {
      nodes.enumerated().sorted {
        $0.element.run.updatedAt == $1.element.run.updatedAt ? $0.offset < $1.offset : $0.element.run.updatedAt > $1.element.run.updatedAt
      }.map(\.element)
    }
    let running = sections.flatMap(\.active)
    return switch tab {
    case .needsYou: byChange(needsYou)
    case .running: byChange(running)
    case .all: byChange(needsYou) + byChange(running) + byChange(sections.flatMap(\.finished))
    }
  }

  /// What waits on a person, else what is under way, else everything.
  var defaultTab: RunTab {
    if !needsYou.isEmpty { return .needsYou }
    return sections.contains { !$0.active.isEmpty } ? .running : .all
  }

  /// The list without the runs a workflow skipped as not its to do, and how many those are.
  static func listed(_ runs: [WorkflowRun], showSkipped: Bool) -> (runs: [WorkflowRun], skipped: Int) {
    let hidden = { (run: WorkflowRun) in run.status == .skipped && run.parentRunId == nil }
    return (showSkipped ? runs : runs.filter { !hidden($0) }, runs.filter(hidden).count)
  }

  /// The words of the filter, each found in the question, the title, the workflow or a tag.
  static func matches(_ node: RunNode, _ text: String) -> Bool {
    let words = text.split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return true }
    let asked = node.flat.first { !$0.questions.isEmpty }?.questions.first
    let haystack = ([asked.map { QuestionView($0).title } ?? "", node.run.title, node.run.workflow] + node.run.tags).joined(separator: " ")
    return words.allSatisfy { haystack.localizedStandardContains($0) }
  }
}

/// A run's state in one word, and what kind of state it is.
struct RunState: Equatable {
  enum Tone { case input, failed, working, quiet, done }
  var word: String
  var tone: Tone

  init(_ node: RunNode) {
    let input = (word: "Needs you", tone: Tone.input)
    let value: (word: String, tone: Tone) =
      if !node.questions.isEmpty {
        input
      } else {
        switch node.run.status {
        case .paused: ("Paused", .failed)
        case .running, .waiting:
          // Something below it holds it up; that is said over what it does meanwhile.
          if node.children.contains(where: \.needsPerson) {
            input
          } else if node.run.status == .running || node.run.detail?.hasPrefix("agent ") == true {
            ("Working", .working)
          } else if node.run.detail?.hasPrefix("sleep ") == true {
            ("Sleeping", .quiet)
          } else if node.run.detail?.hasPrefix("queue ") == true {
            ("Queued", .quiet)
          } else {
            ("Waiting", .quiet)
          }
        case .completed: ("Done", .done)
        case .stopped: ("Stopped", .quiet)
        case .skipped: ("Skipped", .quiet)
        case .cancelled: ("Cancelled", .quiet)
        case .other(let text): (text.isEmpty ? "Unknown" : text.capitalized, .quiet)
        }
      }
    (word, tone) = value
  }
}

extension RunNode {
  /// What the run is at right now, as the line under its title.
  var now: String {
    let detail = run.detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if let asked = questions.first {
      let question = QuestionView(asked).title
      return questions.count > 1 ? "Asks: \(question) and \(questions.count - 1) more" : "Asks: \(question)"
    }
    let below = children.flatMap(\.flat)
    switch run.status {
    case .paused: return detail.isEmpty ? "A step failed" : ResultLine.first(of: detail)
    case .running, .waiting:
      if let holding = below.first(where: { !$0.questions.isEmpty || $0.run.status == .paused }) {
        return "\(holding.run.title): \(holding.now)"
      }
      if run.status == .running { return "Running its own steps" }
      if detail.hasPrefix("agent ") { return "\(detail.dropFirst(6)) is working" }
      if detail.hasPrefix("sleep ") { return "Sleeping at \(detail.dropFirst(6))" }
      if detail.hasPrefix("queue ") { return "Queued for \(detail.dropFirst(6))" }
      let open = below.filter { $0.run.endedAt == nil }
      if open.count == 1 { return "Runs \(open[0].run.title)" }
      if open.count > 1 { return "\(open.count) runs under way" }
      return detail.isEmpty ? "Waiting" : "Waiting for \(detail)"
    case .completed:
      guard let line = ResultLine.all(of: run.result).first else { return "Finished" }
      return ResultLine.first(of: line.label.map { "\($0): \(line.value)" } ?? line.value)
    case .stopped, .skipped, .cancelled: return detail.isEmpty ? "Ended early" : ResultLine.first(of: detail)
    case .other: return detail.isEmpty ? "" : ResultLine.first(of: detail)
    }
  }

  /// The runs it invoked: the detail reaches past the list's window, and the list's copies are live.
  func invoked(with detail: [WorkflowRun]) -> [WorkflowRun] {
    var found = Dictionary(detail.map { ($0.id, $0) }) { $1 }
    var order = detail.map(\.id)
    for child in children {
      if found[child.id] == nil { order.append(child.id) }
      found[child.id] = child.run
    }
    return order.compactMap { found[$0] }
  }
}

/// A run's result as lines a person can read: a sentence, or the fields of an object.
struct ResultLine: Equatable {
  var label: String?
  var value: String

  static func all(of result: JSON) -> [ResultLine] {
    switch result {
    case .null: []
    // The order an object's fields were written in is not kept on the way here, so they go by name.
    case .object(let fields): fields.sorted { $0.key < $1.key }.map { ResultLine(label: $0.key, value: $0.value.string ?? $0.value.serialized()) }
    default: [ResultLine(label: nil, value: result.string ?? result.serialized())]
    }
  }

  static func first(of text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return String(trimmed.prefix { !$0.isNewline }).trimmingCharacters(in: .whitespaces)
  }
}

extension RunSubject {
  /// The number of an issue or pull request, a tracker's own key, else the title or the web host.
  var label: String {
    if kind == "pullRequest", let number = address["number"]?.int { return "#\(number)" }
    if kind == "issue", let key = address["key"]?.string { return key.allSatisfy(\.isNumber) ? "#\(key)" : key }
    if !title.isEmpty { return title }
    return url.flatMap { URL(string: $0)?.host() } ?? kind
  }

  /// The thread it names, in the run's own environment.
  var threadId: String? { kind == "thread" ? address["threadId"]?.string : nil }
  var web: URL? { url.flatMap(QuestionView.webAddress) }
}

/// The queue of questions that wait on a person (workflowInbox.logic.ts).
enum NeedsYou {
  static func kind(_ node: RunNode) -> String? { node.flat.lazy.compactMap(\.questions.first).first?.kind }

  static func askedAt(_ node: RunNode) -> String { node.flat.lazy.compactMap(\.questions.first).first?.askedAt ?? node.run.updatedAt }

  /// The runs that ask or have stopped, and with them those answered here, which keep their place.
  static func queue(
    _ open: [RunNode], answered: [RunNode], asked: [String: WorkflowQuestion] = [:], kind: String?, newestFirst: Bool
  ) -> [RunNode] {
    let listed = Set(open.map(\.id))
    // A run that was answered has lost its question, so what it asked is kept for its place.
    func time(_ node: RunNode) -> String { listed.contains(node.id) ? askedAt(node) : asked[node.id]?.askedAt ?? askedAt(node) }
    func sort(_ node: RunNode) -> String? { listed.contains(node.id) ? Self.kind(node) : asked[node.id]?.kind ?? Self.kind(node) }
    return (open + answered.filter { !listed.contains($0.id) })
      .filter { kind == nil || sort($0) == kind }
      .sorted {
        let (left, right) = (time($0), time($1))
        return left == right ? $0.id < $1.id : newestFirst != (left < right)
      }
  }

  /// The next one still open after the one just answered, else the nearest before it.
  static func next(_ queue: [String], after from: String, isOpen: (String) -> Bool) -> String? {
    guard let at = queue.firstIndex(of: from) else { return queue.first(where: isOpen) }
    return queue[(at + 1)...].first(where: isOpen) ?? queue[..<at].last(where: isOpen)
  }

  /// The open one `step` rows away, passing answered ones; it stays at either end.
  static func step(_ queue: [String], from: String?, by step: Int, isOpen: (String) -> Bool) -> String? {
    let open = queue.filter { isOpen($0) || $0 == from }
    guard !open.isEmpty else { return nil }
    guard let from, let at = open.firstIndex(of: from) else { return step > 0 ? open.first : open.last }
    return open[min(open.count - 1, max(0, at + step))]
  }
}
