import Foundation

/// Threads with a shared goal, kept together in the sidebar. It exists only on its threads, which
/// can be on several machines, and is told apart by its id.
public struct ThreadGroup: Identifiable, Hashable, Sendable {
  public let id: String
  public var name: String
  /// Passed on as it came, so kinds that came after this version stay as they are.
  var iconFields: JSON?

  public var icon: ProjectIcon? { iconFields.flatMap(ProjectIcon.init) }

  /// Nil when nothing is left of the name.
  public init?(named raw: String) {
    guard let name = Self.name(raw) else { return nil }
    (id, self.name) = (UUID().uuidString.lowercased(), name)
  }

  init?(_ json: JSON) {
    guard let id = json["id"]?.string, let name = json["name"]?.string else { return nil }
    (self.id, self.name, iconFields) = (id, name, json["icon"])
  }

  var json: JSON {
    var fields: [String: JSON] = ["id": .string(id), "name": .string(name)]
    fields["icon"] = iconFields
    return .object(fields)
  }

  public func renamed(_ raw: String) -> ThreadGroup? {
    guard let name = Self.name(raw) else { return nil }
    var group = self
    group.name = name
    return group
  }

  /// An icon that stays the same is sent on as it came.
  public func edited(name raw: String, icon: ProjectIcon?) -> ThreadGroup? {
    guard var group = renamed(raw) else { return nil }
    if icon != self.icon { group.iconFields = icon?.json }
    return group
  }

  /// One line of at most 80 UTF-16 units, as T3 accepts it.
  static func name(_ raw: String) -> String? {
    var name = raw.split(whereSeparator: { $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }).joined(separator: " ")
    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    while name.utf16.count > 80 { name.removeLast() }
    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? nil : name
  }

  /// The groups a thread can join, by name. One whose threads are all settled is over.
  public static func open(in threads: some Sequence<ThreadSummary>) -> [ThreadGroup] {
    var groups: [String: ThreadGroup] = [:]
    var open: Set<String> = []
    for thread in threads where !thread.isArchived {
      guard let group = thread.group else { continue }
      // A thread that joined from an older client may lack the icon.
      if groups[group.id]?.iconFields == nil { groups[group.id] = group }
      if !thread.isSettled { open.insert(group.id) }
    }
    return groups.values.filter { open.contains($0.id) }.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
  }
}

/// A shelf cut up into groups and the threads between them.
public enum ShelfPart: Equatable, Sendable {
  case thread(ThreadSummary)
  case group(ThreadGroup, [ThreadSummary])

  /// What it is known by: the group, or the thread.
  public var key: String {
    switch self {
    case .thread(let thread): "thread \(thread.serverId) \(thread.id)"
    case .group(let group, _): "group \(group.id)"
    }
  }

  /// A group stands where its first thread is, or with `groupsFirst` above every thread without one.
  public static func parts(_ threads: [ThreadSummary], groupsFirst: Bool) -> [ShelfPart] {
    let members = Dictionary(grouping: threads.filter { $0.group != nil }) { $0.group!.id }
    guard !members.isEmpty else { return threads.map(ShelfPart.thread) }
    var seen: Set<String> = []
    var (groups, all): ([ShelfPart], [ShelfPart]) = ([], [])
    for thread in threads {
      guard let id = thread.group?.id else {
        all.append(.thread(thread))
        continue
      }
      guard seen.insert(id).inserted else { continue }
      let own = members[id]!
      let part = ShelfPart.group(own.first { $0.group?.icon != nil }?.group ?? own[0].group!, own)
      if groupsFirst { groups.append(part) } else { all.append(part) }
    }
    return groups + all
  }
}
