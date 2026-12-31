import Foundation

/// What dragging a thread or a group to another place in the sidebar changes. The rules are T3's.
public struct ThreadMove: Sendable {
  public struct Row: Hashable, Sendable {
    public let serverId: String
    public let id: String
  }

  public struct Step: Sendable {
    public let serverId: String
    public let command: Command
  }

  /// The thread, or all of the group.
  public let rows: [Row]
  public let shelf: ThreadSummary.Shelf
  /// To be sent one after the other.
  public let steps: [Step]
  /// The rows above it in its new place, nearest first. A group is there as its first thread.
  private let above: [Row]

  /// `index` counts the threads without a group before the move, and among the pinned ones the groups too. `nil` when the thread can't go there or
  /// is there already. `all` has the threads that a filter hides too, whose places are taken.
  public init?(
    _ thread: ThreadSummary, to shelf: ThreadSummary.Shelf, at index: Int, shown: ThreadShelves, all: ThreadShelves,
    now: Date = .now, canWrite: (_ serverId: String) -> Bool
  ) {
    let row = thread.row
    guard canWrite(thread.serverId), let source = ThreadSummary.Shelf.allCases.first(where: { shown[$0].contains { $0.row == row } }), source != .working
    else { return nil }
    var steps: [Command] = []
    var others: [Step] = []
    var order: [Row] = []

    switch shelf {
    case .working, .snoozed: return nil
    case .settled:
      guard source != .settled else { return nil }
      steps = [.settle(threadId: thread.id)]
    case .pinned, .active:
      // Active groups stand above all of these, in an order of their own.
      let parts = shown.parts(of: shelf).filter { shelf == .pinned || !$0.isGroup }
      let old = parts.map(\.lead.row)
      let index = min(max(index, 0), old.count)
      order = old
      order.insert(row, at: index)
      if let place = old.firstIndex(of: row) { order.remove(at: place < index ? place : place + 1) }
      guard order != old else { return nil }

      let keys = Self.keys(shelf, all)
      func writable(_ row: Row) -> Bool { canWrite(row.serverId) }
      let top = shelf == .active ? ThreadSummary.orderKey(now) : nil
      let changes: [(id: Row, key: String)]
      if parts.contains(where: \.isGroup) {
        // Only this one may change: another key for one thread of a group could take it out of its place.
        guard let key = Self.fit(1, in: order, at: order.firstIndex(of: row)!, keys: keys, top: top)?.first else { return nil }
        changes = [(row, key)]
      } else {
        changes = OrderKey.assign(row, in: order.filter { writable($0) || keys[$0] != nil }, keys: keys, top: top, canWrite: writable)
      }
      // Rows on a server that is out of reach can't get a key, so not every order is possible.
      guard changes.allSatisfy({ writable($0.id) }) else { return nil }
      let changed = Set(changes.map(\.id))
      var passedFixed = false, passedChanged = false
      for other in order {
        let isFixed = !writable(other) && keys[other] == nil
        if shelf == .active ? isFixed && passedChanged : changed.contains(other) && passedFixed { return nil }
        passedFixed = passedFixed || isFixed
        passedChanged = passedChanged || changed.contains(other)
      }

      if shelf == .active {
        if thread.pinnedAt != nil { steps.append(.unpin(threadId: thread.id)) }
        if thread.isSettled { steps.append(.unsettle(threadId: thread.id)) }
        if source == .snoozed { steps.append(.unsnooze(threadId: thread.id)) }
      }
      for change in changes {
        let command: Command =
          if shelf == .active { .reorderActive(threadId: change.id.id, key: change.key) }
          else if change.id == row, source != .pinned { .pin(threadId: thread.id, key: change.key) }
          else { .reorderPinned(threadId: change.id.id, key: change.key) }
        if change.id == row { steps.append(command) } else { others.append(Step(serverId: change.id.serverId, command: command)) }
      }
    }
    rows = [row]
    self.shelf = shelf
    self.steps = steps.map { Step(serverId: thread.serverId, command: $0) } + others
    above = order.prefix { $0 != row }.reversed()
  }

  /// A group moves within its shelf, and its threads keep their order. `index` counts what stands
  /// between groups too among the pinned ones, and only the groups among the active ones.
  public init?(
    group: ThreadGroup.ID, on shelf: ThreadSummary.Shelf, at index: Int, shown: ThreadShelves, all: ThreadShelves, now: Date = .now,
    canWrite: (_ serverId: String) -> Bool
  ) {
    guard shelf == .pinned || shelf == .active else { return nil }
    var parts = shown.parts(of: shelf).filter { shelf == .pinned || $0.isGroup }
    guard let place = parts.firstIndex(where: { $0.id == group }), case .group(_, let members) = parts[place] else { return nil }
    let part = parts.remove(at: place)
    let index = min(max(index > place ? index - 1 : index, 0), parts.count)
    guard index != place else { return nil }
    parts.insert(part, at: index)
    // Those that are pinned only through another thread of the group follow it.
    let moving = members.filter { shelf == .active || $0.pinnedAt != nil }
    guard moving.allSatisfy({ canWrite($0.serverId) }),
      let fresh = Self.fit(moving.count, in: parts.map(\.lead.row), at: index, keys: Self.keys(shelf, all), top: shelf == .active ? ThreadSummary.orderKey(now) : nil)
    else { return nil }
    rows = members.map(\.row)
    self.shelf = shelf
    steps = zip(moving, fresh).map { thread, key in
      Step(serverId: thread.serverId, command: shelf == .active ? .reorderActive(threadId: thread.id, key: key) : .reorderPinned(threadId: thread.id, key: key))
    }
    above = parts.prefix(index).map(\.lead.row).reversed()
  }

  /// What every thread is sorted by on the shelf, or would be.
  private static func keys(_ shelf: ThreadSummary.Shelf, _ all: ThreadShelves) -> [Row: String] {
    var keys: [Row: String] = [:]
    for thread in ThreadSummary.Shelf.allCases.flatMap({ all[$0] }) {
      keys[thread.row] = shelf == .pinned ? thread.pinOrder : all.activeKeys[thread.row] ?? thread.activeOrder
    }
    return keys
  }

  /// Keys between the neighbours of a place, or `nil` when one of them has none.
  private static func fit(_ count: Int, in order: [Row], at place: Int, keys: [Row: String], top: String?) -> [String]? {
    let before = place > 0 ? order[place - 1] : nil, after = place + 1 < order.count ? order[place + 1] : nil
    guard before.map({ keys[$0] != nil }) != false, after.map({ keys[$0] != nil }) != false else { return nil }
    return OrderKey.within(before.flatMap { keys[$0] }, after.flatMap { keys[$0] }, count: count, taken: Set(keys.values), top: top)
  }

  /// The shelves as they will be, to show while the server is still busy with the move.
  public func applied(to shelves: ThreadShelves) -> ThreadShelves {
    var shelves = shelves
    let threads = rows.compactMap { shelves.remove($0) }
    let listed = shelves[shelf].map(\.row)
    let place = above.lazy.compactMap { listed.firstIndex(of: $0) }.first.map { $0 + 1 } ?? 0
    for thread in threads.reversed() { shelves.insert(thread, in: shelf, at: place) }
    return shelves
  }

  /// The servers show it in its new place. Threads of other groups can stand in between, which nobody sees.
  public func isDone(in shelves: ThreadShelves) -> Bool { applied(to: shelves).parts(of: shelf) == shelves.parts(of: shelf) }
}

extension ThreadShelves {
  public func parts(of shelf: ThreadSummary.Shelf) -> [ShelfPart] { ShelfPart.parts(self[shelf], groupsFirst: shelf == .active) }
}

extension ShelfPart {
  /// The thread whose place it has.
  var lead: ThreadSummary {
    switch self {
    case .thread(let thread): thread
    case .group(_, let members): members[0]
    }
  }

  var isGroup: Bool { if case .group = self { true } else { false } }
  var id: ThreadGroup.ID? { if case .group(let group, _) = self { group.id } else { nil } }
}

extension ThreadSummary {
  public var row: ThreadMove.Row { .init(serverId: serverId, id: id) }
}
