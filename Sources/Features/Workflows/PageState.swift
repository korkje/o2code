import Foundation
import O2Core
import Observation
import T3Kit

/// What the workflows page shows, apart from the view so commands and links can set it.
@Observable final class PageState {
  static let shared = PageState()

  enum Section: String, CaseIterable {
    case runs, workflows, schedules, definitions

    var title: String {
      switch self {
      case .runs: "Runs"
      case .workflows: "Workflows"
      case .schedules: "Scheduled Tasks"
      case .definitions: "Definitions"
      }
    }
  }

  enum Sheet: Identifiable {
    case start(StartModel)
    case editor(EditorModel)
    case deliveries(DeliveriesModel)

    var id: ObjectIdentifier {
      switch self {
      case .start(let model): ObjectIdentifier(model)
      case .editor(let model): ObjectIdentifier(model)
      case .deliveries(let model): ObjectIdentifier(model)
      }
    }
  }

  var section = Section.runs
  /// The picked server. Nil follows the first that is online.
  var serverId: Server.ID?
  /// Scheduled tasks of every server, as T3 lists them.
  var allServers = true
  var runId: String?
  /// Nil opens on what waits on a person, else what runs.
  var tab: RunTab?
  /// Show the runs of one workflow only.
  var workflow: String?
  var filter = ""
  /// Only questions of one kind, in Needs You.
  var kind: String?
  var newestFirst = false
  /// What was answered here since the app started, by run, which stays listed and ticked.
  var answered: [String: Answered] = [:]
  /// The choice a number key picked, which Return sends.
  var armed: (question: String, choice: String)?
  /// Counted up to ask the views to do what only they can: send the armed choice, take the keyboard.
  var sends = 0
  var reasonAsks = 0
  var filterAsks = 0

  struct Answered {
    var server: Server.ID
    var node: RunNode
    var choice: String
  }

  /// The runs listed beside the picked one.
  struct Listing {
    var all: [RunNode]
    var rows: [RunNode]
    var tab: RunTab
    var needsYou: Int
    var skipped: Int
    /// The kinds of the open questions, with their names and how many each has.
    var kinds: [(kind: String, label: String, count: Int)]
    /// Open questions the filters hide.
    var hidden = 0
  }

  func listing(_ feed: Feed, server: Server.ID) -> Listing {
    let snapshot = feed.snapshot
    let (runs, skipped) = RunGroups.listed(snapshot.runs, showSkipped: showSkipped)
    let groups = RunGroups(workflows: snapshot.workflows, runs: runs, questions: snapshot.questions)
    let shownTab = tab ?? groups.defaultTab
    func kept(_ nodes: [RunNode]) -> [RunNode] {
      nodes.filter { node in workflow.map(node.involves) != false && RunGroups.matches(node, filter) }
    }
    // Needs You lists the run that asks, not the one that invoked it, so its question shows when picked.
    let open = groups.needsYou.flatMap(\.flat).filter { !$0.questions.isEmpty || $0.run.status == .paused }
    let done = answered.values.filter { $0.server == server }.map { entry in
      groups.everyNode.first { $0.id == entry.node.id } ?? entry.node
    }
    let names = snapshot.workflows.reduce(into: [String: String]()) { $0.merge($1.asks) { $1 } }
    let kinds = Dictionary(grouping: open.compactMap(NeedsYou.kind), by: { $0 })
      .map { (kind: $0.key, label: names[$0.key] ?? "Other", count: $0.value.count) }
      .sorted { $0.label.localizedCompare($1.label) == .orderedAscending }
    var listing = Listing(all: groups.everyNode, rows: [], tab: shownTab, needsYou: open.count, skipped: skipped, kinds: kinds)
    if shownTab == .needsYou {
      let asked = answered.compactMapValues { $0.node.questions.first }
      listing.rows = NeedsYou.queue(kept(open), answered: kept(done), asked: asked, kind: kind, newestFirst: newestFirst)
      listing.hidden = open.count - listing.rows.filter { node in open.contains { $0.id == node.id } }.count
    } else {
      listing.rows = kept(groups.list(shownTab))
    }
    return listing
  }

  /// A key pressed on the queue: J and K move, a number picks a choice, Return sends it.
  func press(_ key: String, feed: Feed, server: Server.ID) -> Bool {
    let listing = listing(feed, server: server)
    guard listing.tab == .needsYou else { return false }
    let ids = listing.rows.map(\.id)
    let current = runId ?? ids.first
    let question = listing.rows.first { $0.id == current }?.questions.first
    func isOpen(_ id: String) -> Bool { listing.rows.contains { $0.id == id && $0.needsPerson && answered[id] == nil } }
    switch key {
    case "j", "k": runId = NeedsYou.step(ids, from: current, by: key == "j" ? 1 : -1, isOpen: isOpen) ?? current
    case "/": filterAsks += 1
    case "r":
      guard question != nil else { return false }
      reasonAsks += 1
    case "\r":
      guard armed != nil, armed?.question == question?.id else { return false }
      sends += 1
    case "\u{1B}":
      guard armed != nil else { return false }
      armed = nil
    default:
      guard let number = Int(key), let question else { return false }
      let choices = QuestionView(question).choices
      guard choices.indices.contains(number - 1) else { return false }
      armed = (question.id, choices[number - 1].value)
    }
    return true
  }

  /// A question was answered here: its run stays ticked and the queue moves on.
  func record(_ choice: String, _ node: RunNode, feed: Feed, server: Server.ID) {
    let listing = listing(feed, server: server)
    answered[node.id] = Answered(server: server, node: node, choice: choice)
    armed = nil
    // The tab would follow what is left to answer, and leave when nothing is.
    if tab == nil { tab = listing.tab }
    guard listing.tab == .needsYou, (runId ?? listing.rows.first?.id) == node.id else { return }
    runId = NeedsYou.next(listing.rows.map(\.id), after: node.id) { id in id != node.id && answered[id] == nil } ?? node.id
  }
  var showSkipped = false
  var sheet: Sheet?
  var deleting: (server: Server.ID, task: ScheduledTask)?
  var stopping: (server: Server.ID, run: WorkflowRun)?

  func server(_ model: AppModel) -> Server? {
    model.server(serverId)
      ?? model.servers.first { $0.status == .online && Automations.shared.feed($0.id).workflows == .ready }
      ?? model.servers.first { $0.status == .online } ?? model.servers.first
  }

  /// Opens the page on one run, from a link or the details card.
  func show(run: String, on server: Server.ID, model: AppModel) {
    (section, serverId, runId, tab, workflow, filter) = (.runs, server, run, .all, nil, "")
    model.destination = .page(.workflows)
  }

  func edit(_ task: ScheduledTask?, on server: Server, model: AppModel, template: ScheduleTemplate? = nil) {
    section = .schedules
    model.destination = .page(.workflows)
    sheet = .editor(EditorModel(server: server, task: task, template: template, model: model))
  }
}
