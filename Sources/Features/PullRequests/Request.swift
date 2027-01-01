import Foundation
import T3Kit

nonisolated extension JSON {
  func text(_ key: String) -> String { self[key]?.string ?? "" }
  func items(_ key: String) -> [JSON] { self[key]?.array ?? [] }
  func has(_ key: String) -> Bool { self[key]?.bool == true }
  func names(_ key: String) -> [String] { items(key).compactMap(\.string) }
  /// Objects merge key by key, anything else is replaced.
  func laid(under top: JSON) -> JSON {
    guard let fields = object, let over = top.object else { return top.isNull ? self : top }
    return .object(fields.merging(over) { $0.laid(under: $1) })
  }
  func adding(_ values: [String: JSON]) -> JSON {
    .object((object ?? [:]).merging(values) { $1 }.filter { !$0.value.isNull })
  }
  var webURL: URL? {
    guard let url = URL(string: text("url")), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { return nil }
    return url
  }
  var stateLabel: String { text("state") == "open" && has("isDraft") ? "Draft" : text("state").capitalized }

  var failure: String? {
    if let detail = self["detail"]?.string ?? self["requirement"]?.string { return detail }
    for child in (array ?? []) + ["error", "cause", "defect"].compactMap({ self[$0] }) {
      if let message = child.failure { return message }
    }
    switch text("reason") {
    case "cli-missing": return "The tool for this host isn’t installed."
    case "cli-unauthenticated": return "Sign in to this host in T3 Code."
    case "repository-without-project": return "Add a project from this host in T3 Code."
    case "provider-unsupported": return "This host doesn’t support browsing pull requests."
    default: return self["message"]?.string
    }
  }
}

nonisolated func explain(_ error: Error) -> String {
  if case ConnectionError.rejected(let cause) = error, let message = cause.failure { return message }
  return error.localizedDescription
}

/// Panel.value is a JSON object with serverId plus T3's projectId, host, repository and integer number.
nonisolated struct Request: Hashable, Identifiable {
  let server: String
  let project: String
  let host: String
  let repository: String
  let number: Int

  init?(_ data: JSON, server: String? = nil) {
    guard let server = server ?? data["serverId"]?.string, !server.isEmpty,
      let number = data["number"]?.number.flatMap(Int.init(exactly:)), number > 0,
      !data.text("repository").isEmpty, !data.text("projectId").isEmpty,
      let host = data["host"]?.string ?? data.webURL?.host, !host.isEmpty else { return nil }
    self.server = server
    self.project = data.text("projectId")
    self.host = host
    self.number = number
    repository = data.text("repository")
  }

  var id: String { input.adding(["serverId": JSON(server)]).serialized() }
  var key: JSON { ["host": JSON(host), "repository": JSON(repository), "number": .number(Double(number))] }
  var input: JSON { key.adding(["projectId": JSON(project)]) }
  var label: String { "#\(number)" }

  func link(_ thread: String, url: String?, commandId: String = UUID().uuidString.lowercased()) -> JSON {
    key.adding([
      "threadId": JSON(thread), "commandId": JSON(commandId), "url": JSON(url),
      "type": url == nil ? "thread.pull-request.unlink" : "thread.pull-request.link",
      "source": url == nil ? .null : "manual",
    ])
  }

  /// Ends the watch that wakes the thread's agent when this changes.
  func unwatch(_ thread: String, commandId: String = UUID().uuidString.lowercased()) -> JSON {
    key.adding(["type": "thread.pull-request.watch", "threadId": JSON(thread), "commandId": JSON(commandId), "watching": false])
  }

  /// What someone types to link: a link, or a number in the thread's own repository.
  static func named(_ text: String, repository: String?, project: String, server: String) -> (ref: Request, url: String)? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var address = text
    if let number = text.wholeMatch(of: /#?([1-9]\d*)/) {
      // A project's repository is named by host and path, such as github.com/owner/name.
      guard let repository, repository.contains("/") else { return nil }
      let path = repository.hasPrefix("github.com/") ? "pull" : repository.contains("gitlab") ? "-/merge_requests" : "pull"
      address = "https://\(repository)/\(path)/\(number.1)"
    }
    guard let url = URL(string: address), let data = parse(url),
      let ref = Request(data.adding(["projectId": JSON(project)]), server: server) else { return nil }
    return (ref, address)
  }

  /// resolveChangeRequestLinkTarget in T3: the project checked out from the link's repository, else,
  /// beside a thread, one that can read its host. Without one the link belongs to the browser.
  static func home(of link: JSON, among projects: [(id: String, server: String, repository: String?)],
                   beside thread: (project: String, server: String)?) -> (id: String, server: String)? {
    let candidates = thread.map { thread in
      projects.filter { $0.server == thread.server }.sorted { a, _ in a.id == thread.project }
    } ?? projects
    let wanted = "\(link.text("host"))/\(link.text("repository"))".lowercased()
    var found = candidates.first { $0.repository?.lowercased() == wanted }
    if found == nil, let thread {
      found = candidates.first { $0.repository?.lowercased().hasPrefix(link.text("host").lowercased() + "/") == true }
        ?? candidates.first { $0.id == thread.project && $0.repository == nil }
    }
    return found.map { ($0.id, $0.server) }
  }

  static func parse(_ url: URL) -> JSON? {
    guard let host = url.host, ["http", "https"].contains(url.scheme), url.user == nil else { return nil }
    let parts = url.pathComponents.dropFirst().map { $0 }
    guard let i = parts.indices.first(where: { $0 >= 2 && ["pull", "pulls", "merge_requests", "pull-requests", "pullrequest"].contains(parts[$0].lowercased()) }),
      i + 1 < parts.count, let n = Int(parts[i+1]), n > 0 else { return nil }
    let end = parts[i-1] == "-" ? i-1 : i
    guard end >= 2 else { return nil }
    return ["host": JSON(host), "repository": JSON(parts[..<end].joined(separator: "/")), "number": .number(Double(n)), "url": JSON(url.absoluteString)]
  }
}

nonisolated enum Change {
  case action(String, String? = nil)
  case comment(String)
  case reply(String, String)
  case resolve(String, Bool)
  case reaction(String?, String, Bool)
  case review(String, String, [JSON])
  case edit(String, String)
  case reviewer(JSON)
  case label(JSON)
  case viewed(String, Bool)
  case maintainerEdits(Bool)
  case editComment(String, String, String)
  case writeGuide
  case stack(StackPlan, String, method: String?)

  func request(_ ref: Request, head: JSON?) -> (method: String, input: JSON) {
    func call(_ method: String, _ fields: [String: JSON]) -> (String, JSON) {
      ("pullRequests." + method, ref.input.adding(fields))
    }
    switch self {
    case let .action(action, method):
      return call("runAction", ["action": JSON(action), action == "update-branch" ? "updateMethod" : "mergeMethod": JSON(method),
                                // Only a merge is pinned to the commit the reader was shown.
                                "expectedHeadSha": ["merge", "enable-auto-merge"].contains(action) ? head ?? .null : .null,
                                "replyWithSummary": true])
    case let .comment(body): return call("comment", ["body": JSON(body)])
    case let .reply(id, body): return call("replyToThread", ["threadId": JSON(id), "body": JSON(body)])
    case let .resolve(id, resolved): return call("setThreadResolution", ["threadId": JSON(id), "resolved": .bool(resolved)])
    case let .reaction(id, content, on):
      return call("setReaction", ["subjectId": JSON(id), "content": JSON(content), "reacted": .bool(on)])
    case let .review(verdict, body, drafts):
      return call("submitReview", ["verdict": JSON(verdict), "body": JSON(body), "comments": .array(drafts), "expectedHeadSha": head ?? .null])
    case let .edit(title, body): return call("update", ["title": JSON(title), "body": JSON(body)])
    case let .reviewer(item):
      return call("requestReviewers", ["reviewers": [["id": item["id"] ?? .null, "kind": item["kind"] ?? .null]], "requested": .bool(!item.has("isRequested"))])
    case let .label(item): return call("setLabels", ["labels": [JSON(item.text("name"))], "applied": .bool(!item.has("isApplied"))])
    case let .maintainerEdits(on): return call("update", ["maintainerCanModify": .bool(on)])
    case let .editComment(id, kind, body): return call("updateComment", ["commentId": JSON(id), "kind": JSON(kind), "body": JSON(body)])
    case .writeGuide: return call("generateReviewGuide", [:])
    case let .stack(plan, action, method):
      return call("runAction", plan.input(action, method: method, head: head))
    case let .viewed(path, on): return call("setFilesViewed", ["files": [["path": JSON(path), "viewed": .bool(on)]]])
    }
  }
}

nonisolated extension Change {
  /// Posts a comment and then closes or reopens (performCommentAction). A comment that fails is thrown
  /// and nothing else happens. Once it is up, a refusal of the second step is returned instead, so that
  /// nothing offers to post the comment again.
  nonisolated(nonsending) static func comment(_ body: String, then action: String,
                      send: (Change) async throws -> Void) async throws -> String? {
    try await send(.comment(body))
    do { try await send(.action(action)) }
    catch { return Permissions.failure(action, explain(error)) }
    return nil
  }
}

nonisolated struct Permissions {
  let detail: JSON
  var host: JSON { detail["capabilities"] ?? .null }
  var viewer: JSON { detail["viewerPermissions"] ?? .null }
  func allows(_ key: String) -> Bool { host.has(key) && viewer.has(key) }
  var verdicts: [String] {
    ["comment", "approve", "request-changes"].filter {
      host["review"]?.names("verdicts").contains($0) == true && viewer.names("verdicts").contains($0)
    }
  }
  var merges: [String] {
    host.names("mergeMethods").filter { ["merge","squash","rebase","fast-forward"].contains($0) && detail["mergeCapabilities"]?.has($0) == true }
  }
  var updates: [String] {
    host.names("updateMethods").filter { ["merge","rebase"].contains($0) && viewer.names("updateMethods").contains($0) }
  }
}
