import Foundation
import O2Core
import T3Kit

func terminalNumber(_ id: String) -> String? {
  id.lowercased().wholeMatch(of: /term(?:inal)?-([0-9]+)(?:-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})?/).map { String($0.1) }
}

func nextID(_ ids: [String]) -> String {
  let used = Set(ids.compactMap(terminalNumber))
  var number = 1
  while used.contains(String(number)) { number += 1 }
  return "term-\(number)"
}

struct Group: Identifiable {
  let id = UUID()
  var items: [Session]
  var stacked = false
}

struct TabLayout: Codable, Equatable {
  struct Split: Codable, Equatable {
    var ids: [String]
    var stacked: Bool
  }

  let groups: [Split]
  let selected: String?
}

/// As in T3, a terminal is either in the drawer or in one tab on the right, and an id stays taken
/// until its close has finished.
@Observable final class Placement {
  static let shared = Placement(key: AppModel.isStudio ? nil : "terminal.panels")
  /// By thread, then by tab.
  var panels: [String: [Panel.ID: TabLayout.Split]] = [:] {
    didSet { if let key { UserDefaults.standard.set(try? JSONEncoder().encode(panels), forKey: key) } }
  }
  var closing: [String: Set<String>] = [:]
  /// When the thread in the window came forward.
  @ObservationIgnored var arrived = ContinuousClock.now - .seconds(60)
  @ObservationIgnored private let key: String?

  init(key: String? = nil) {
    self.key = key
    if let data = key.flatMap(UserDefaults.standard.data) { panels = (try? JSONDecoder().decode([String: [Panel.ID: TabLayout.Split]].self, from: data)) ?? [:] }
  }

  /// Ends a shell and deletes its history.
  func end(_ id: String, of threadId: String, in thread: String, _ connection: Connection) {
    closing[thread, default: []].insert(id)
    let target: [String: JSON] = ["threadId": .string(threadId), "terminalId": .string(id)]
    Task {
      do {
        _ = try await connection.call("terminal.close", .object(target.merging(["deleteHistory": true]) { $1 }))
      } catch {
        // As T3 does when the close fails.
        _ = try? await connection.call("terminal.write", .object(target.merging(["data": "exit\n"]) { $1 }))
      }
      closing[thread]?.remove(id)
    }
  }

  func onPanels(_ thread: String) -> Set<String> {
    Set((panels[thread] ?? [:]).values.flatMap(\.ids))
  }

  /// The tab on the right that has a terminal.
  func holder(_ thread: String, of id: String) -> Panel.ID? {
    panels[thread]?.first { $0.value.ids.contains(id) }?.key
  }

  /// A closed tab gives its terminals back to the drawer.
  func keep(_ thread: String, open: [Panel.ID]) {
    let kept = panels[thread]?.filter { open.contains($0.key) }
    if kept != panels[thread] { panels[thread] = kept }
  }
}

/// The terminals one place shows: the drawer, or a tab on the right.
@Observable final class Tabs {
  var launch: Launch?
  var groups = [Group]()
  var selected: String?
  var closing: Session?
  func askToClose(_ session: Session) {
    if Choices.shared.asksBeforeClosingTerminal { closing = session } else { close(session.id) }
  }
  var loaded = false
  var problem: String?
  var retry = 0
  /// Goes up when the keyboard should go to the terminal in front.
  var focus = 0
  @ObservationIgnored private let made = ContinuousClock.now
  /// Which thread this is, across servers.
  @ObservationIgnored var thread = ""
  /// The tab on the right this is, or nil for the drawer.
  @ObservationIgnored var panel: Panel.ID?
  /// The last terminal here was closed.
  @ObservationIgnored var emptied: () -> Void = {}
  @ObservationIgnored var placement = Placement.shared
  @ObservationIgnored private var listed = [String: JSON]()
  @ObservationIgnored private var connection: Connection?
  private var manager: String?
  var all: [Session] { groups.flatMap(\.items) }
  var current: Session? { all.first { $0.id == selected } }
  var group: Group? { groups.first { group in group.items.contains { $0.id == selected } } }

  var layout: TabLayout {
    TabLayout(groups: groups.map { .init(ids: $0.items.map(\.id), stacked: $0.stacked) }, selected: selected)
  }

  private func belongs(_ id: String) -> Bool {
    if placement.closing[thread]?.contains(id) == true { return false }
    guard let panel else { return !placement.onPanels(thread).contains(id) }
    return placement.panels[thread]?[panel]?.ids.contains(id) == true
  }

  // The server owns session lifetimes. A saved layout must never recreate a closed shell.
  func restore(_ layout: TabLayout) {
    var remaining = all
    var restored = [Group]()
    for split in layout.groups {
      var items = [Session]()
      for id in split.ids.prefix(4) {
        if let index = remaining.firstIndex(where: { $0.id == id }) { items.append(remaining.remove(at: index)) }
      }
      if !items.isEmpty { restored.append(Group(items: items, stacked: split.stacked)) }
    }
    groups = restored + remaining.map { Group(items: [$0]) }
    if let id = layout.selected, all.contains(where: { $0.id == id }) { select(id) }
  }

  func follow(_ connection: Connection, preferred: String, saved: TabLayout?) async {
    self.connection = connection
    problem = nil
    do {
      try await connection.stream("subscribeTerminalMetadata", [:]) { events in
        for event in events {
          try Task.checkCancellation()
          self.receive(event, preferred: preferred, saved: saved)
        }
      }
      if !Task.isCancelled { problem = "The terminal list is unavailable." }
    } catch {
      if !Task.isCancelled { problem = terminalFailure(error) }
    }
  }

  func receive(_ event: JSON, preferred: String = "", saved: TabLayout? = nil) {
    switch event["type"]?.string {
    case "snapshot":
      let summaries = event["terminals"]?.array?.filter { $0["threadId"]?.string == launch?.thread } ?? []
      let next = Dictionary(summaries.compactMap { summary in summary["terminalId"]?.string.map { ($0, summary) } }) { $1 }
      let manager = event["managerId"]?.string
      // A restarted server has forgotten its shells, and reattaching brings them back.
      let gone = loaded && self.manager == manager ? listed.keys.filter { next[$0] == nil } : []
      self.manager = manager
      listed = next
      for id in gone { remove(id) }
      for summary in summaries.sorted(by: { ($0["terminalId"]?.string ?? "") < ($1["terminalId"]?.string ?? "") }) { update(summary) }
      if !loaded { load(preferred: preferred, saved: saved) }
    case "upsert":
      if let summary = event["terminal"], summary["threadId"]?.string == launch?.thread, let id = summary["terminalId"]?.string {
        listed[id] = summary
        update(summary)
      }
    case "remove":
      if event["threadId"]?.string == launch?.thread, let id = event["terminalId"]?.string {
        listed[id] = nil
        remove(id)
      }
    default: break
    }
  }

  private func load(preferred: String, saved: TabLayout?) {
    if let panel {
      if let held = placement.panels[thread]?[panel] {
        restore(TabLayout(groups: [held], selected: saved?.selected))
      } else if let summary = listed[preferred], !placement.onPanels(thread).contains(preferred) {
        placement.panels[thread, default: [:]][panel] = .init(ids: [preferred], stacked: false)
        update(summary)
      }
    } else if let saved {
      restore(saved)
    }
    if groups.isEmpty { add() }
    if listed[preferred] != nil && all.contains(where: { $0.id == preferred }) { select(preferred) }
    // A terminal that was open already when the thread came forward leaves the keyboard to the message box, as in T3.
    if abs((made - placement.arrived) / .milliseconds(1)) < 300 { focus = 0 }
    loaded = true
    hold()
  }

  /// Shows what belongs here now that a tab on the right has opened or closed.
  func sync() {
    guard loaded else { return }
    for id in all.map(\.id) where !belongs(id) { drop(id) }
    for id in listed.keys.sorted() where belongs(id) { update(listed[id]!) }
  }

  private func update(_ summary: JSON) {
    guard let launch, let id = summary["terminalId"]?.string, belongs(id) else { return }
    if let session = all.first(where: { $0.id == id }) {
      session.rename(summary)
    } else {
      insert(Session(id, launch: launch, summary: summary), stacked: nil, selecting: selected == nil)
    }
  }

  private func insert(_ session: Session, stacked: Bool?, selecting: Bool) {
    session.tabs = self
    if panel != nil, !groups.isEmpty {
      groups[0].items.append(session)
      if let stacked { groups[0].stacked = stacked }
    } else if let stacked, let index = groups.firstIndex(where: { $0.id == group?.id }) {
      groups[index].stacked = stacked
      groups[index].items.append(session)
    } else {
      groups.append(Group(items: [session]))
    }
    if selecting { select(session.id) }
    hold()
  }

  /// Remembers what a tab on the right holds.
  private func hold() {
    guard let panel, let first = groups.first else { return }
    placement.panels[thread, default: [:]][panel] = .init(ids: first.items.map(\.id), stacked: first.stacked)
  }

  /// Brings forward a terminal that was asked for by id, once it is here.
  func take(_ id: String) -> Bool {
    guard loaded, all.contains(where: { $0.id == id }) else { return false }
    select(id)
    return true
  }

  func select(_ id: String) {
    selected = id
    focus += 1
  }

  var canSplit: Bool { (group?.items.count ?? 0) < 4 }

  func add(stacked: Bool? = nil) {
    guard let launch, stacked == nil || canSplit else { return }
    let taken = Array(listed.keys) + all.map(\.id) + Array(placement.onPanels(thread)) + Array(placement.closing[thread] ?? [])
    let id = nextID(taken)
    if let panel {
      var held = placement.panels[thread]?[panel] ?? .init(ids: [], stacked: false)
      held.ids.append(id)
      placement.panels[thread, default: [:]][panel] = held
    }
    insert(Session(id, launch: launch, summary: nil), stacked: stacked, selecting: true)
  }

  /// Ends the shell and deletes its history.
  func close(_ id: String) {
    guard all.contains(where: { $0.id == id }) else { return }
    if let connection, let launch { placement.end(id, of: launch.thread, in: thread, connection) }
    remove(id)
  }

  func remove(_ id: String) {
    let had = all.contains { $0.id == id }
    drop(id)
    if let panel, var held = placement.panels[thread]?[panel] {
      held.ids.removeAll { $0 == id }
      placement.panels[thread]?[panel] = held
    }
    if had && groups.isEmpty { emptied() }
  }

  private func drop(_ id: String) {
    guard let index = all.firstIndex(where: { $0.id == id }) else { return }
    let mates = groups.first { $0.items.contains { $0.id == id } }?.items.map(\.id) ?? []
    for i in groups.indices { groups[i].items.removeAll { $0.id == id } }
    groups.removeAll { $0.items.isEmpty }
    if selected == id {
      selected = nil
      // T3 picks the next in the same split, then the one before, then the neighbouring tab.
      let at = mates.firstIndex(of: id) ?? 0
      let mate = mates.dropFirst(at + 1).first ?? mates.prefix(at).last
      if !all.isEmpty { select(mate ?? all[min(index, all.count - 1)].id) }
    }
  }

  func cycle(_ offset: Int) {
    let items = all
    guard let i = items.firstIndex(where: { $0.id == selected }) else { return }
    select(items[(i + offset + items.count) % items.count].id)
  }
}
