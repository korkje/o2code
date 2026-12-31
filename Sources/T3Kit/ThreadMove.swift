import Foundation

/// What dragging a thread to another place in the sidebar changes. The rules are T3's.
public struct ThreadMove: Sendable {
  public struct Row: Hashable, Sendable {
    public let serverId: String
    public let id: String
  }

  public struct Step: Sendable {
    public let serverId: String
    public let command: Command
  }

  public let row: Row
  public let shelf: ThreadSummary.Shelf
  /// To be sent one after the other.
  public let steps: [Step]
  /// The rows above it in its new place, nearest first.
  private let above: [Row]

  /// `index` counts the rows of `shown` before the move. `nil` when the thread can't go there or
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
      let old = shown[shelf].map(\.row)
      let index = min(max(index, 0), old.count)
      order = old
      order.insert(row, at: index)
      if let place = old.firstIndex(of: row) { order.remove(at: place < index ? place : place + 1) }
      guard order != old else { return nil }

      let everything = ThreadSummary.Shelf.allCases.flatMap { all[$0] }
      let active = Set(all.active.map(\.row))
      var keys: [Row: String] = [:]
      for other in everything {
        keys[other.row] = shelf == .pinned ? other.pinOrder : active.contains(other.row) ? other.activeKey : other.activeOrder
      }
      func writable(_ row: Row) -> Bool { canWrite(row.serverId) }
      let changes = OrderKey.assign(
        row, in: order.filter { writable($0) || keys[$0] != nil }, keys: keys,
        top: shelf == .active ? ThreadSummary.orderKey(now) : nil, canWrite: writable)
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
    self.row = row
    self.shelf = shelf
    self.steps = steps.map { Step(serverId: thread.serverId, command: $0) } + others
    above = order.prefix { $0 != row }.reversed()
  }

  /// The shelves as they will be, to show while the server is still busy with the move.
  public func applied(to shelves: ThreadShelves) -> ThreadShelves {
    var shelves = shelves
    guard let thread = shelves.remove(row) else { return shelves }
    let rows = shelves[shelf].map(\.row)
    let place = above.lazy.compactMap { rows.firstIndex(of: $0) }.first.map { $0 + 1 } ?? 0
    shelves.insert(thread, in: shelf, at: place)
    return shelves
  }
}

extension ThreadSummary {
  public var row: ThreadMove.Row { .init(serverId: serverId, id: id) }
}
