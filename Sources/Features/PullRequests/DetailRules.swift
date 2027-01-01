import Foundation
import O2Core
import T3Kit

/// Whether a one-click Approve is offered, or already given (resolvePullRequestViewerReview).
nonisolated enum ViewerReview: Equatable {
  case approve, approved

  /// `verdicts` are each reviewer's latest, by login, and whether it was on an earlier commit.
  static func of(_ detail: JSON, canApprove: Bool, verdicts: [(login: String, state: String, outdated: Bool)]) -> ViewerReview? {
    let viewer = detail.text("viewer").lowercased()
    guard detail.text("state") == "open", !detail.has("isDraft"), canApprove, !viewer.isEmpty,
      detail["author"]?.text("login").lowercased() != viewer else { return nil }
    let own = verdicts.first { $0.login.lowercased() == viewer }
    return own.map { $0.state.uppercased() == "APPROVED" && !$0.outdated } == true ? .approved : .approve
  }
}

/// The command that checks a pull request out in a terminal, as each host's tool words it.
nonisolated enum CheckoutCommand {
  static func of(_ detail: JSON, number: Int) -> String? {
    let repository = detail.webURL.map { url -> String in
      var parts = url.pathComponents.dropFirst().map { $0 }
      if let pull = parts.lastIndex(where: { ["pull", "pulls", "merge_requests", "pull-requests"].contains($0) }) { parts = Array(parts[..<pull]) }
      if parts.last == "-" { parts.removeLast() }
      return "\(url.scheme ?? "https")://\(url.host ?? "")/\(parts.joined(separator: "/"))"
    }
    switch detail.text("provider") {
    case "github": return "gh pr checkout \(number)"
    case "gitlab": return "glab mr checkout \(number)"
    case "azure-devops": return "az repos pr checkout --id \(number)"
    case "cursor-origin": return "origin pr checkout \(number)"
    case "gitcafe": return "cafe pr checkout \(number)"
    case "tanstack-source": return "src pr checkout \(number)"
    case "forgejo":
      guard let repository else { return nil }
      return "git fetch '\(repository.replacing("'", with: "'\\''"))' refs/pull/\(number)/head && git checkout -B pulls/\(number) FETCH_HEAD"
    case "bitbucket":
      let branch = detail.text("headBranch"), head = detail.text("headRepositoryNameWithOwner")
      // Only what no shell would read as anything else.
      guard head.wholeMatch(of: /[\w.-]+\/[\w.-]+/) != nil, branch.wholeMatch(of: /[\w.\/-]+/) != nil, !branch.hasPrefix("-") else { return nil }
      return "git clone --single-branch --branch \(branch) https://bitbucket.org/\(head).git t3code-pr-\(number)"
    default: return nil
    }
  }
}
