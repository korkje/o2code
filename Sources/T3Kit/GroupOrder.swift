import Foundation

/// Where the threads of a group stand. The rules are T3's (packages/client-runtime/src/state/threadSort.ts):
/// a group has the place of its first thread, and doesn't move when one of its threads runs or joins.
enum GroupOrder {
  typealias Row = ThreadMove.Row

  /// Keys for the listed threads that are in a group, `nil` for those without a place. `context` has
  /// the threads of other shelves too, so one that is settled still holds the place of its group.
  /// - own: the key a person gave the thread. The date is when the group got its second thread, for the first one only.
  /// - first: the place of the first thread when nobody gave it one.
  /// - movedAt: when the thread got its key.
  static func keys(
    _ listed: [ThreadSummary], among context: [ThreadSummary], own: (ThreadSummary, Date?) -> String?,
    first: (ThreadSummary, Date) -> String?, movedAt: (ThreadSummary) -> Date
  ) -> [Row: String?] {
    var result: [Row: String?] = [:]
    let shown = Set(listed.lazy.filter { $0.group != nil }.map(\.row))
    guard !shown.isEmpty else { return result }
    let groups = Dictionary(grouping: context.filter { $0.group != nil && !$0.isArchived }) { $0.group!.id }
    for members in groups.values where members.contains(where: { shown.contains($0.row) }) {
      let members = members.sorted { ($0.createdAt, $0.id, $0.serverId) < ($1.createdAt, $1.id, $1.serverId) }
      let formedAt = members.count > 1 ? members[1].createdAt : .distantFuture
      let owned = members.enumerated().map { own($1, $0 == 0 ? formedAt : nil) }
      let placed = zip(members, owned).compactMap { thread, key in key.map { (key: $0, at: movedAt(thread)) } }
      let start = owned[0] ?? first(members[0], formedAt)
      var floor = start
      if owned[0] != nil { floor = placed.map(\.key).min(by: OrderKey.precedes) }
      for (index, thread) in members.enumerated() {
        var key = index == 0 ? start : owned[index]
        if key == nil {
          // Below those that had their place before it came, so moving one later doesn't take it along.
          var base = floor
          for other in placed where other.at < thread.createdAt && base.map({ OrderKey.precedes($0, other.key) }) != false { base = other.key }
          key = base.map { $0 + "n" }
          floor = key
        }
        if shown.contains(thread.row) { result[thread.row] = .some(key) }
      }
    }
    return result
  }
}
