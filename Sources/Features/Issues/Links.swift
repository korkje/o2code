import Foundation
import T3Kit

// Which issue a link means: client-runtime/src/issueLinks.ts.

nonisolated enum IssueLinks {
  private struct GitLink {
    var tracker: String
    var scope: String
    var key: String
  }

  /// A git host's issue page, told by the shape of its path. Whether the host really is one is up to
  /// there being a project on it.
  private static func gitLink(_ url: URL) -> GitLink? {
    guard let host = url.host()?.lowercased(), host != "bitbucket.org", host != "linear.app" else { return nil }
    let path = url.path(percentEncoded: false)
    if let match = path.prefixMatch(of: /\/((?!groups\/)[^\/]+(?:\/[^\/]+)+)\/-\/(?:issues(?:\/incident)?|work_items)\/(\d+)(?=\/|$)/) {
      return GitLink(tracker: "gitlab", scope: String(match.1).lowercased(), key: String(match.2))
    }
    let isForgejo = host.split(separator: ".").contains { ["codeberg", "forgejo", "gitea"].contains($0) }
    if isForgejo, let match = path.prefixMatch(of: /\/([^\/]+(?:\/[^\/]+)+)\/issues\/(\d+)(?=\/|$)/) {
      return GitLink(tracker: "forgejo", scope: String(match.1).lowercased(), key: String(match.2))
    }
    if let match = path.prefixMatch(of: /\/([^\/]+\/[^\/]+)\/issues\/(\d+)(?=\/|$)/) {
      return GitLink(tracker: "github", scope: String(match.1).lowercased(), key: String(match.2))
    }
    return nil
  }

  private static func linearLink(_ url: URL) -> (workspace: String, scope: String, key: String)? {
    guard ["http", "https"].contains(url.scheme), url.host()?.lowercased() == "linear.app",
      let match = url.path().prefixMatch(of: /\/([^\/]+)\/issue\/([A-Za-z][A-Za-z0-9]*)-(\d+)(?=\/|$)/)
    else { return nil }
    let team = match.2.uppercased()
    return (String(match.1), team, "\(team)-\(match.3)")
  }

  /// The reference a link resolves to on one server: read through the project bound to its host and
  /// scope, else any on the same tracker and host lending its sign-in. A lookalike host matches no
  /// project and stays an ordinary link. `trackers` is the server's `issueTrackers.list`, without
  /// which only git hosts resolve.
  static func resolve(_ url: URL, projects: [ProjectName], preferred: String? = nil, trackers: JSON? = nil) -> IssueRef? {
    guard ["http", "https"].contains(url.scheme), url.user() == nil else { return nil }
    func first(_ candidates: [ProjectName]) -> ProjectName? { candidates.first { $0.id == preferred } ?? candidates.first }
    if let linear = linearLink(url) { return resolve(linear, projects: projects, preferred: preferred, trackers: trackers) }
    guard let link = gitLink(url), let host = url.host()?.lowercased() else { return nil }
    let authority = url.port.map { "\(host):\($0)" } ?? host
    func repository(_ project: ProjectName) -> (host: String, scope: String)? {
      guard let value = project.repository?.lowercased(), let slash = value.firstIndex(of: "/") else { return nil }
      return (String(value[..<slash]), String(value[value.index(after: slash)...]))
    }
    var onHost = projects.filter { repository($0)?.host == authority }
    if onHost.isEmpty { onHost = projects.filter { repository($0)?.host == host } }
    let own = first(onHost.filter { repository($0)?.scope == link.scope })
    guard let lender = own ?? first(onHost), let bound = repository(lender) else { return nil }
    return IssueRef(
      server: lender.server, project: lender.id, tracker: link.tracker, host: bound.host,
      scope: own == nil ? link.scope : bound.scope, key: link.key)
  }

  /// Team keys repeat across workspaces, so only an account that reaches the link's workspace counts.
  private static func resolve(
    _ link: (workspace: String, scope: String, key: String), projects: [ProjectName], preferred: String?, trackers: JSON?
  ) -> IssueRef? {
    guard let trackers else { return nil }
    let accounts = Set((trackers.items("trackers") + trackers.items("accounts")).filter {
      $0.text("tracker") == "linear" && $0["account"]?.string != nil && $0.text("workspace").lowercased() == link.workspace.lowercased()
    }.map { $0.text("accountId") })
    if accounts.isEmpty { return nil }
    let bindings = (trackers["bindings"]?.object ?? [:]).merging(trackers["accountBindings"]?.object ?? [:]) { $1 }
    let bound = projects.filter { project in
      guard let binding = bindings[project.id] else { return false }
      return binding.text("tracker") == "linear" && accounts.contains(binding.text("accountId"))
    }
    func scope(_ project: ProjectName) -> String? {
      guard let binding = bindings[project.id] else { return nil }
      return ([binding.text("scope")] + binding.items("additionalScopes").compactMap(\.string))
        .first { $0.lowercased() == link.scope.lowercased() }
    }
    func first(_ candidates: [ProjectName]) -> ProjectName? { candidates.first { $0.id == preferred } ?? candidates.first }
    let own = first(bound.filter { scope($0) != nil })
    guard let lender = own ?? first(bound) else { return nil }
    return IssueRef(
      server: lender.server, project: lender.id, tracker: "linear", host: "linear.app",
      scope: own.flatMap(scope) ?? link.scope, key: link.key)
  }
}
