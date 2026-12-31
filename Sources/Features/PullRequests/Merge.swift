import Foundation
import T3Kit

/// Merging from outside the pull request's own page, by T3's rules.
nonisolated enum Merge {
  /// resolvePullRequestMergeMethod: what was picked here, else the project's, else the last one used.
  static func method(_ allowed: [String], current: String? = nil, project: String?, last: String) -> String {
    for method in [current, project, last] { if let method, allowed.contains(method) { return method } }
    return allowed.first ?? "merge"
  }

  /// The project's own choice, which can be "none", else the machine's.
  static func projectDefault(_ settings: JSON, project: String) -> String? {
    if let own = settings["projectSettingsOverrides"]?[project]?["pullRequestMergeMethod"] { return own.string }
    return settings["pullRequestMergeMethod"]?.string
  }

  /// pullRequestHostActions: what each host said it can do.
  static func hostActions(_ providers: [JSON]) -> [String: Set<String>] {
    Dictionary(providers.compactMap { provider in
      provider["actions"]?.array.map { (provider.text("host").lowercased(), Set($0.compactMap(\.string))) }
    }) { $1 }
  }

  /// pullRequestQuickActions, for one row. A host that reported nothing has T3's guess for GitHub.
  static func quickActions(_ row: JSON, host: String, reported: [String: Set<String>]) -> [String] {
    let actions = reported[host.lowercased()] ?? (row.text("provider") == "github" ? ["close", "merge", "ready", "reopen"] : [])
    let forState = switch row.text("state") {
    case "closed": ["reopen"]
    case "open": row.has("isDraft") ? ["close", "ready"] : ["close", "merge"]
    default: [String]()
    }
    return forState.filter(actions.contains)
  }

  /// Why a row's pull request can't be merged now, once it has been read. Nil when it can.
  static func refusal(_ detail: JSON, stack: JSON) -> String? {
    let access = Permissions(detail: detail)
    if detail.text("state") != "open" { return "This pull request is no longer open." }
    if detail.text("mergeability") == "conflicting" { return "This pull request conflicts with its base branch." }
    if detail.has("isDraft") { return "This pull request is still a draft." }
    if access.merges.isEmpty { return "No merge method is available for this repository." }
    if !access.can("merge") { return "This pull request cannot be merged." }
    if access.host.has("stackActions") && !stack.isNull { return "Open this pull request to merge its stack." }
    if detail.has("unresolvedThreadsBlockMerge") { return Permissions.threadsBlockMerge }
    return nil
  }

  static func question(number: Int, method: String) -> String {
    "This merges #\(number) using \(["squash": "squash", "rebase": "rebase", "fast-forward": "fast-forward"][method] ?? "merge")."
  }
}

/// The one thing a linked pull request's row offers (resolveThreadPanelPullRequestAction).
nonisolated enum RowAction: Equatable { case resolve, ready, fix, merge }

nonisolated extension Permissions {
  static let threadsBlockMerge = "Resolve all threads before merging."

  var rowAction: RowAction? {
    guard detail.text("state") == "open" else { return nil }
    if detail.text("mergeability") == "conflicting" { return .resolve }
    if detail.has("isDraft") { return can("ready") ? .ready : nil }
    if checksState == "failing" { return .fix }
    if checksState == "pending" { return nil }
    return can("merge") ? .merge : nil
  }
}
