import Foundation
import T3Kit

/// The conversation and history of one pull request, ordered and filtered as T3 does.
nonisolated enum Activity {
  struct Item: Hashable, Identifiable, Sendable {
    enum Kind: Hashable, Sendable { case opened, commit, comment, thread, merged, closed }
    let kind: Kind
    let id: String
    let at: Date
    /// The comment, thread or commit itself; the pull request for opened, merged and closed.
    let value: JSON
  }

  /// Loose comments and review threads, oldest first; a thread sits where its first remark was made.
  static func conversation(_ activity: JSON) -> [Item] {
    let loose = activity.items("comments")
    let byId = Dictionary(loose.map { ($0.text("id"), $0) }) { first, _ in first }
    var claimed = Set<String>()
    var items = [Item]()
    for thread in activity.items("reviewThreads") + activity.items("overviewThreads") {
      let comments = thread.items("comments").map { byId[$0.text("id")] ?? $0 }.sorted { time($0) < time($1) }
      guard let first = comments.first else { continue }
      claimed.formUnion(comments.map { $0.text("id") })
      items.append(Item(kind: .thread, id: "thread:" + thread.text("id"), at: time(first), value: thread.adding(["comments": .array(comments)])))
    }
    items += loose.filter { !claimed.contains($0.text("id")) }
      .map { Item(kind: .comment, id: $0.text("id"), at: time($0), value: $0) }
    return sorted(items)
  }

  /// Everything that happened, oldest first.
  static func timeline(detail: JSON, activity: JSON) -> [Item] {
    var items = conversation(activity)
    if let at = detail["createdAt"]?.date { items.append(Item(kind: .opened, id: "opened", at: at, value: detail)) }
    items += activity.items("commits").map {
      Item(kind: .commit, id: $0.text("oid"), at: $0["committedDate"]?.date ?? .distantPast, value: $0)
    }
    // A merge also closes, so only one of the two is told.
    if let at = detail["mergedAt"]?.date { items.append(Item(kind: .merged, id: "merged", at: at, value: detail)) }
    else if let at = detail["closedAt"]?.date { items.append(Item(kind: .closed, id: "closed", at: at, value: detail)) }
    return sorted(items)
  }

  private static func time(_ value: JSON) -> Date { value["createdAt"]?.date ?? .distantPast }
  private static func sorted(_ items: [Item]) -> [Item] {
    items.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
  }

  /// Comments without a verdict that follow each other are folded into one row.
  static func rows(_ items: [Item]) -> [[Item]] {
    var rows = [[Item]]()
    var folding = false
    for item in items {
      let plain = item.kind == .comment && outcome(item.value["reviewState"]?.string) == nil
      if plain && folding { rows[rows.count - 1].append(item) } else { rows.append([item]) }
      folding = plain
    }
    return rows
  }

  static func outcome(_ state: String?) -> String? {
    guard let state = state?.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "_", with: "-") else { return nil }
    return ["approved", "changes-requested", "dismissed"].contains(state) ? state : nil
  }

  static func verdict(_ state: String) -> String {
    switch outcome(state) {
    case "approved": "Approved"
    case "changes-requested": "Changes requested"
    case "dismissed": "Review dismissed"
    default: state.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").lowercased().capitalizedFirst
    }
  }

  /// A body holding only a bot's hidden notes has nothing to show.
  static func hasBody(_ comment: JSON) -> Bool {
    !comment.text("body").replacing(/<!--(?s:.*?)-->/, with: "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  // MARK: Comment filter

  static func matches(_ comment: JSON, bots: Bool, resolved: Bool, provider: String) -> Bool {
    let state = outcome(comment["reviewState"]?.string)
    // A withdrawn approval on GitLab is its own event; hiding it would leave the approval standing.
    if provider == "gitlab" && comment.text("kind") == "review" && state == "dismissed" { return true }
    if !resolved && state == "dismissed" { return false }
    return bots || comment["author"]?.has("isBot") != true || state == "approved" || state == "changes-requested"
  }

  static func comments(of item: Item) -> [JSON] { item.kind == .thread ? item.value.items("comments") : [item.value] }

  static func shown(_ items: [Item], bots: Bool, resolved: Bool, provider: String) -> [Item] {
    items.filter { item in
      if !resolved && item.kind == .thread && item.value.has("isResolved") { return false }
      // A person's reply keeps a bot's finding beside it.
      return comments(of: item).contains { matches($0, bots: bots, resolved: resolved, provider: provider) }
    }
  }

  // MARK: Reviewers

  struct Reviewer: Hashable {
    let login: String
    let state: String
    /// Given before the newest commit.
    let outdated: Bool
  }

  /// Each person's latest verdict, or that they commented, plus those still asked.
  static func reviewers(activity: JSON, requested: [JSON]) -> [Reviewer] {
    var verdicts = [String: JSON](), remarks = [String: JSON](), order = [String]()
    for review in activity.items("comments") where review.text("kind") == "review" {
      let state = review.text("reviewState").uppercased().replacingOccurrences(of: "-", with: "_")
      guard ["APPROVED", "CHANGES_REQUESTED", "DISMISSED", "COMMENTED"].contains(state) else { continue }
      let login = review["author"]?.text("login") ?? ""
      let key = login.isEmpty ? "ghost:" + review.text("id") : login.lowercased()
      if !order.contains(key) { order.append(key) }
      let previous = state == "COMMENTED" ? remarks[key] : verdicts[key]
      if let previous, time(review) < time(previous) { continue }
      if state == "COMMENTED" { remarks[key] = review } else { verdicts[key] = review }
    }
    let newest = activity.items("commits").compactMap { $0["committedDate"]?.date }.max() ?? .distantPast
    var found = [String: Reviewer]()
    for (key, review) in verdicts {
      let confirmed = review["approvalConfirmed"]?.bool
      let state = review.text("reviewState").uppercased().replacingOccurrences(of: "-", with: "_")
      if confirmed == false || state == "DISMISSED" { continue }
      found[key] = Reviewer(login: review["author"]?.text("login") ?? "", state: state, outdated: confirmed == nil && time(review) < newest)
    }
    for actor in activity.items("currentApprovers") {
      let key = actor.text("login").lowercased()
      if !order.contains(key) { order.append(key) }
      found[key] = Reviewer(login: actor.text("login"), state: "APPROVED", outdated: false)
    }
    for (key, review) in remarks where verdicts[key] == nil && found[key] == nil {
      found[key] = Reviewer(login: review["author"]?.text("login") ?? "", state: "COMMENTED", outdated: false)
    }
    var result = order.compactMap { found[$0] }
    for actor in requested where found[actor.text("login").lowercased()] == nil {
      result.append(Reviewer(login: actor.text("login"), state: "", outdated: false))
    }
    return result
  }

  // MARK: Checks

  static func describe(checks: [JSON]) -> String {
    if checks.isEmpty { return "No checks reported" }
    func count(_ states: String...) -> Int { checks.count { states.contains($0.text("status")) } }
    let total = checks.count, failed = count("failure", "cancelled")
    var parts = [String]()
    if count("pending") > 0 { parts.append("\(count("pending")) of \(total) running") }
    if count("action-required") > 0 { parts.append("\(count("action-required")) of \(total) awaiting action") }
    if failed > 0 { parts.append(parts.isEmpty ? "\(failed) of \(total) failing" : "\(failed) failed") }
    if parts.isEmpty { return count("success") == total ? "All checks passed" : "\(count("success")) of \(total) passing" }
    return parts.joined(separator: " · ")
  }

  static func status(check: JSON) -> String {
    let status = check.text("status")
    if status == "action-required" && check.text("url").contains(/\/actions\/runs\/\d+(\/|$)/) { return "Awaiting approval" }
    return ["pending": "Running", "action-required": "Awaiting action", "success": "Passed", "failure": "Failed",
            "cancelled": "Cancelled", "skipped": "Skipped", "neutral": "Neutral"][status] ?? verdict(status)
  }
}

nonisolated extension String {
  var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
