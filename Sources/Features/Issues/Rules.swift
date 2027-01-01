import Foundation
import SwiftUI
import T3Kit

// How an issue reads and what may be done to it: client-runtime/src/issuePresentation.ts and
// issueSelection.ts.

nonisolated enum Keys {
  /// A team key already names its team; an issue number needs its repository.
  static func includesScope(_ displayKey: String, scope: String) -> Bool { displayKey.hasPrefix("\(scope)-") }
  static func display(_ displayKey: String, scope: String) -> String {
    includesScope(displayKey, scope: scope) ? displayKey : "\(scope) \(displayKey)"
  }
}

nonisolated enum Events {
  static func sentence(_ kind: String, _ detail: String?) -> String {
    let detail = detail.flatMap { $0.isEmpty ? nil : $0 }
    return switch kind {
    case "closed":
      detail.map { "closed this as \($0.replacing(/[-_]+/, with: " ").trimmingCharacters(in: .whitespaces).lowercased())" }
        ?? "closed this"
    case "reopened": "reopened this"
    case "labeled": detail.map { "added the \($0) label" } ?? "added a label"
    case "unlabeled": detail.map { "removed the \($0) label" } ?? "removed a label"
    case "assigned": detail.map { "assigned \($0)" } ?? "assigned someone"
    case "unassigned": detail.map { "unassigned \($0)" } ?? "unassigned someone"
    case "renamed": detail.map { "renamed this to “\($0)”" } ?? "renamed this"
    case "referenced": detail.map { "referenced this from \($0)" } ?? "referenced this"
    case "state-changed": detail.map { "moved this to \($0)" } ?? "changed the state"
    default: "changed this"
    }
  }
}

/// What the person may do to an issue here: it being inside a project's scope, what the tracker can
/// do at all, and what it grants this account.
nonisolated struct WriteAccess: Sendable {
  var blocked: String?
  var comment = false
  var edit = false
  var labels = false
  var assignees = false
  var react = false
  /// The states the issue can move to; empty when it may not be moved.
  var states: [IssueState] = []

  init(_ detail: JSON, canWrite: Bool = true) {
    blocked = !canWrite ? "This connection can read but not write."
      : !detail.has("writable") ? "This issue is outside every project’s own repository, so it is read-only here." : nil
    guard blocked == nil else { return }
    let can = detail["capabilities"] ?? .null, may = detail["viewerPermissions"] ?? .null
    comment = can.has("comment") && may.has("comment")
    edit = can.has("edit") && may.has("edit")
    labels = can.has("labels") && may.has("labels")
    assignees = can.has("assignees") && may.has("assignees")
    react = can.has("reactions")
    let current = detail["state"]?.text("name")
    if may.has("setState") { states = detail.items("states").map(IssueState.init).filter { $0.name != current } }
  }
}

/// A picker's changes to a set the tracker replaces whole, so they become one write when it closes.
nonisolated struct Picks: Sendable {
  private(set) var add: [String] = []
  private(set) var remove: [String] = []

  /// `id` is what the tracker takes for someone newly picked; `held` is what it has for them now.
  mutating func toggle(_ id: String, held: String?) {
    if let held {
      if remove.contains(where: { $0.lowercased() == held.lowercased() }) {
        remove.removeAll { $0.lowercased() == held.lowercased() }
      } else {
        remove.append(held)
      }
    } else if add.contains(id) {
      add.removeAll { $0 == id }
    } else {
      add.append(id)
    }
  }

  func includes(_ id: String, held: String?) -> Bool {
    if let held { !remove.contains { $0.lowercased() == held.lowercased() } } else { add.contains(id) }
  }

  /// The set to write: nil when the picks leave the issue as the tracker already has it.
  func write(held: [String]) -> [String]? {
    let removed = Set(remove.map { $0.lowercased() })
    let after = held.filter { !removed.contains($0.lowercased()) } + add.filter { !held.contains($0) }
    return Set(after) == Set(held) && after.count == held.count ? nil : after
  }
}

nonisolated enum Candidates {
  /// Accents, case and the two Greek sigmas don't tell names apart.
  static func fold(_ text: String) -> String {
    text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
      .replacingOccurrences(of: "ς", with: "σ")
  }

  static func labels(_ labels: [IssueLabel], matching query: String) -> [IssueLabel] {
    let needle = fold(query.trimmingCharacters(in: .whitespaces))
    if needle.isEmpty { return labels }
    return labels.filter { fold("\($0.name) \($0.description ?? "")").contains(needle) }
  }

  /// The loaded people a query matches by name or the tracker's own search also found, then the
  /// people only that search found.
  static func people(_ loaded: [Person], searched: [Person], matching query: String) -> [Person] {
    let needle = fold(query.trimmingCharacters(in: .whitespaces))
    let known = Set(loaded.map(\.id)), found = Set(searched.map(\.id))
    return loaded.filter { found.contains($0.id) || needle.isEmpty || fold("\($0.login) \($0.name ?? "")").contains(needle) }
      + searched.filter { !known.contains($0.id) }
  }
}

/// Older comments, walked back a page at a time from the newest ones the detail carries.
nonisolated struct OlderComments: Sendable {
  /// The detail's cursor these pages continue from.
  private var seed: String?
  private var comments: [JSON] = []
  private var next: String?
  /// Counts the reads of the detail, so a page asked for before one is dropped.
  private(set) var reads = 0

  mutating func refreshed() {
    seed = nil
    comments = []
    next = nil
    reads += 1
  }

  func cursor(for detail: JSON) -> String? {
    let newest = detail["commentsCursor"]?.string
    return newest != nil && seed == newest ? next : newest
  }

  func comments(for detail: JSON) -> [JSON] {
    let current = detail.items("comments")
    guard let newest = detail["commentsCursor"]?.string, seed == newest else { return current }
    return Self.prepend(comments, to: current)
  }

  mutating func add(_ page: JSON, for detail: JSON, asked reads: Int) {
    guard reads == self.reads, let newest = detail["commentsCursor"]?.string else { return }
    comments = Self.prepend(page.items("comments"), to: seed == newest ? comments : [])
    seed = newest
    next = page["nextCursor"]?.string
  }

  private static func prepend(_ older: [JSON], to current: [JSON]) -> [JSON] {
    let seen = Set(current.map { $0.text("id") })
    return older.filter { !seen.contains($0.text("id")) } + current
  }
}

/// A label's color as a host writes it, six hex digits with or without the sign.
nonisolated enum IssueColor {
  static func of(_ text: String?) -> Color? {
    guard var digits = text, !digits.isEmpty else { return nil }
    if digits.hasPrefix("#") { digits.removeFirst() }
    guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
    return Color(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
  }
}
