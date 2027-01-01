import Foundation
import T3Kit

// Copied from PullRequests/Request.swift, which this part can't import.
nonisolated extension JSON {
  func text(_ key: String) -> String { self[key]?.string ?? "" }
  func items(_ key: String) -> [JSON] { self[key]?.array ?? [] }
  func has(_ key: String) -> Bool { self[key]?.bool == true }
  func adding(_ values: [String: JSON]) -> JSON {
    .object((object ?? [:]).merging(values) { $1 }.filter { !$0.value.isNull })
  }
  var webURL: URL? { Web.url(text("url")) }
}

nonisolated enum Web {
  static func url(_ text: String) -> URL? {
    guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
    return url
  }
}

/// What the server said went wrong, in words for a person.
nonisolated func explain(_ error: Error) -> String {
  guard case ConnectionError.rejected(let cause) = error else { return error.localizedDescription }
  return failure(cause) ?? error.localizedDescription
}

private nonisolated func failure(_ cause: JSON) -> String? {
  // T3's three ways a tracker is not there at all.
  switch cause.text("reason") {
  case "tool-missing": return "The tool this tracker is read through is not installed or set up."
  case "unauthenticated": return "This tracker has no working credentials."
  case "tracker-unsupported": return "Issues cannot be browsed for this project yet."
  default: break
  }
  if let detail = cause["detail"]?.string, !detail.isEmpty { return detail }
  for child in (cause.array ?? []) + ["error", "cause", "defect"].compactMap({ cause[$0] }) {
    if let message = failure(child) { return message }
  }
  return cause["message"]?.string
}

/// Which issue, in the words every issue call takes, and which server it is read through.
nonisolated struct IssueRef: Hashable, Sendable {
  let server: String
  let project: String
  let tracker: String
  /// Lower case, as hosts compare. Empty where the tracker has only its public host.
  let host: String
  let scope: String
  let key: String

  init(server: String, project: String, tracker: String, host: String, scope: String, key: String) {
    self.server = server
    self.project = project
    self.tracker = tracker
    self.host = host.lowercased()
    self.scope = scope
    self.key = key
  }

  init?(_ data: JSON, server: String? = nil) {
    guard let server = server ?? data["serverId"]?.string, !server.isEmpty,
      !data.text("projectId").isEmpty, !data.text("tracker").isEmpty, !data.text("scope").isEmpty, !data.text("key").isEmpty
    else { return nil }
    self.init(
      server: server, project: data.text("projectId"), tracker: data.text("tracker"), host: data.text("host"),
      scope: data.text("scope"), key: data.text("key"))
  }

  /// The issue without the project it is read through.
  var issue: JSON { ["tracker": JSON(tracker), "host": JSON(host), "scope": JSON(scope), "key": JSON(key)] }
  var input: JSON {
    issue.adding(["projectId": JSON(project), "host": host.isEmpty ? .null : JSON(host)])
  }
  var scopeInput: JSON {
    var fields = input.object ?? [:]
    fields["key"] = nil
    return .object(fields)
  }
  var panelValue: String { input.adding(["serverId": JSON(server)]).serialized() }

  /// Whether two references name one issue, whichever project or server reads it.
  func isSame(_ link: JSON) -> Bool {
    tracker == link.text("tracker") && key.lowercased() == link.text("key").trimmingCharacters(in: .whitespaces).lowercased()
      && host == link.text("host").trimmingCharacters(in: .whitespaces).lowercased()
      && scope.lowercased() == link.text("scope").trimmingCharacters(in: .whitespaces).lowercased()
  }
}

nonisolated struct Person: Hashable, Sendable {
  var login: String
  var name: String?
  /// The tracker's own id, which only the people offered for assigning have.
  var id: String
  var avatar: String?

  init(login: String, name: String? = nil, id: String? = nil, avatar: String? = nil) {
    self.avatar = avatar
    self.login = login
    self.name = name
    self.id = id ?? login
  }

  init?(_ data: JSON) {
    guard let login = data["login"]?.string, !login.isEmpty else { return nil }
    self.init(login: login, name: data["name"]?.string, id: data["id"]?.string, avatar: data["avatarUrl"]?.string)
  }
}

nonisolated struct IssueLabel: Hashable, Sendable {
  var name: String
  var color: String?
  var description: String?

  init(name: String, color: String? = nil, description: String? = nil) {
    self.name = name
    self.color = color
    self.description = description
  }

  init?(_ data: JSON) {
    guard let name = data["name"]?.string, !name.isEmpty else { return nil }
    self.init(name: name, color: data["color"]?.string, description: data["description"]?.string)
  }
}

nonisolated struct IssueState: Hashable, Sendable {
  var isOpen: Bool
  /// The tracker's own name, which is what people read and what a move asks for.
  var name: String
  var closeReason: String?

  init(isOpen: Bool, name: String, closeReason: String? = nil) {
    self.isOpen = isOpen
    self.name = name
    self.closeReason = closeReason
  }

  init(_ data: JSON) {
    self.init(
      isOpen: data.text("category") != "closed", name: data["name"]?.string ?? data.text("category"),
      closeReason: data["closeReason"]?.string)
  }

  /// Closed without being done, such as not planned or a duplicate.
  var isDropped: Bool { !isOpen && closeReason != nil && closeReason?.lowercased() != "completed" }
  var symbol: String { isOpen ? "smallcircle.filled.circle" : isDropped ? "slash.circle" : "checkmark.circle" }
  var title: String { name.prefix(1).uppercased() + name.dropFirst() }
}

/// One row of a listing, and everything a detail has that a row has.
nonisolated struct Issue: Hashable, Sendable, Identifiable {
  var ref: IssueRef
  var displayKey: String
  var title: String
  var url: String
  var author: String?
  var state: IssueState
  var createdAt: Date
  var updatedAt: Date
  var closedAt: Date?
  var assignees: [Person]
  var labels: [IssueLabel]
  var commentCount: Int
  var projectTitle: String

  var id: IssueRef { ref }

  init?(_ data: JSON, server: String) {
    guard let ref = IssueRef(data, server: server), let title = data["title"]?.string else { return nil }
    self.ref = ref
    self.title = title
    displayKey = data["displayKey"]?.string ?? ref.key
    url = data.text("url")
    author = data["author"]?["login"]?.string
    state = IssueState(data["state"] ?? .null)
    createdAt = data["createdAt"]?.date ?? .distantPast
    updatedAt = data["updatedAt"]?.date ?? createdAt
    closedAt = data["closedAt"]?.date
    assignees = data.items("assignees").compactMap(Person.init)
    labels = data.items("labels").compactMap(IssueLabel.init)
    commentCount = data["commentCount"]?.int ?? 0
    projectTitle = data.text("projectTitle")
  }
}

nonisolated enum TrackerKind {
  static func name(_ kind: String) -> String {
    [
      "github": "GitHub", "gitlab": "GitLab", "azure-devops": "Azure DevOps", "forgejo": "Forgejo",
      "bitbucket": "Bitbucket", "linear": "Linear", "jira": "Jira",
    ][kind] ?? kind
  }

  /// Trackers that stand on their own, connected with a key rather than through a git host's sign-in.
  static func isStandalone(_ kind: String) -> Bool { kind == "linear" || kind == "jira" }
}

/// One tracker on one host, as a listing reports it.
nonisolated struct Tracker: Hashable, Sendable {
  var kind: String
  var host: String
  var projectCount: Int
  var capabilities: JSON
  var configured: Bool
  var detail: String

  init(_ data: JSON) {
    kind = data.text("tracker")
    host = data.text("host")
    projectCount = data["projectCount"]?.int ?? 0
    capabilities = data["capabilities"] ?? .null
    configured = data.has("configured")
    detail = data.text("detail")
  }

  var key: String { Tracker.key(kind, host) }
  static func key(_ kind: String, _ host: String) -> String { "\(kind) \(host.lowercased())" }
  var name: String { TrackerKind.name(kind) }
  var searches: Bool { capabilities.has("search") }
}
