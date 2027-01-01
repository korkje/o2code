import Foundation
import O2Core
import T3Kit

/// Stand-ins for clicks and for real trackers, so a test run can drive this part unseen.
extension IssuesFeature {
  private static var heldRef: IssueRef?

  /// The issue open on the page, read in full.
  private static func chosen(_ model: AppModel) async -> Issue? {
    guard let ref = selected, let data = try? await Tracking.shared.call("issues.detail", ref.input, on: model.server(ref.server)) else { return nil }
    return Issue(data.adding(["projectId": JSON(ref.project)]), server: ref.server)
  }

  /// `issues:<what>` steps for dev/studio.sh, such as `issues:made-up` or `issues:select:#12`.
  static func addStudioSteps(to app: inout Extensions) {
    app.studioSteps["issues"] = { value, _, model in
      let step = IssueStep(value)
      switch step.what {
      case "made-up":
        // Made-up trackers, so nothing reaches a real one and a picture never shows a real account.
        let madeUp = MadeUpTrackers(projects: model.projects.map { ($0.id, $0.title) })
        Tracking.shared.madeUp = madeUp.answer
        Tracking.shared.forget()
      case "mode":
        MadeUpTrackers.mode = step.argument
        Tracking.shared.forget()
      case "open":
        // As a link in a message would, but never on to the browser when this part passes on it.
        if let url = URL(string: step.argument), !Extensions.app.linkHandlers.contains(where: { $0(url, model) }) { print("not taken:", step.argument) }
      case "hold": heldRef = IssuesFeature.selected
      case "beside":
        // The held issue in the panel, which is how one is read beside a thread.
        if let held = heldRef { model.show(Panel(.issue, held.panelValue, title: "#\(held.key)")) }
      case "compose": IssuesUI.shared.composing = true
      case "close-sheets": (IssuesUI.shared.composing, IssuesUI.shared.linking) = (false, nil)
      case "linking": IssuesUI.shared.linking = await chosen(model)
      case "start": if let issue = await chosen(model) { Handoff.start(issue, in: model) }
      case "state-of":
        print(
          "[\(step.argument)] to:", model.destination.map { String(describing: $0).prefix(60) } ?? "none", "| draft", model.draft.debugDescription,
          "| panels", model.panels.open.map(\.title), "| problem", model.problem ?? "none", "| new draft", Drafts.shared.new.title.debugDescription)
      default: NotificationCenter.default.post(name: .issueStep, object: value)
      }
    }
  }
}

/// Answers the issue calls from a few made-up issues, and remembers what is written to them.
private final class MadeUpTrackers {
  static var mode = ""
  private var issues: [[String: JSON]] = []
  private var comments: [String: [JSON]] = [:]
  private let projects: [(id: String, title: String)]
  private let repository = "example-org/storefront"

  init(projects: [(id: String, title: String)]) {
    self.projects = projects.isEmpty ? [("none", "storefront")] : projects
    seed()
  }

  private func ago(_ hours: Double) -> JSON { .date(Date.now.addingTimeInterval(-hours * 3600)) }
  private func person(_ login: String) -> JSON { ["login": JSON(login), "name": .null, "avatarUrl": .null] }
  private func label(_ name: String) -> JSON { ["name": JSON(name), "color": "8a8a8a"] }
  private func state(_ category: String, _ name: String, _ reason: String? = nil) -> JSON {
    JSON.object([:]).adding(["category": JSON(category), "name": JSON(name), "closeReason": JSON(reason)])
  }

  private func add(
    _ key: String, _ title: String, tracker: String = "github", state: JSON? = nil, author: String = "sam", assignees: [String] = [],
    labels: [String] = [], comments count: Int = 0, hours: Double, project: Int = 0
  ) {
    let host = tracker == "linear" ? "linear.app" : "github.com"
    let scope = tracker == "linear" ? "ENG" : repository
    let project = projects[project % projects.count]
    issues.append([
      "tracker": JSON(tracker), "host": JSON(host), "scope": JSON(scope), "key": JSON(key),
      "displayKey": JSON(tracker == "linear" ? key : "#\(key)"), "title": JSON(title),
      "url": JSON(tracker == "linear" ? "https://linear.app/example/issue/\(key)" : "https://github.com/\(scope)/issues/\(key)"),
      "author": person(author), "state": state ?? self.state("open", "open"), "createdAt": ago(hours == 0 ? 0 : hours + 72), "updatedAt": ago(hours),
      "closedAt": .null, "assignees": .array(assignees.map(person)), "labels": .array(labels.map(label)),
      "commentCount": .number(Double(count)), "projectId": JSON(project.id), "projectTitle": JSON(project.title),
    ])
  }

  private func seed() {
    add("128", "Checkout loses the basket when the session is renewed", assignees: ["avery"], labels: ["bug", "checkout"], comments: 4, hours: 2)
    add("127", "Add a dark appearance to receipts", author: "avery", labels: ["enhancement"], hours: 20)
    add("121", "Search is slow with many thousands of products and several filters applied at the same time", assignees: ["riley", "avery"],
        labels: ["performance", "search", "bug", "customer"], comments: 12, hours: 30)
    add("119", "Prices round differently in the basket and on the receipt", author: "riley", labels: ["bug"], comments: 1, hours: 80)
    add("117", "Translate the order emails", labels: ["enhancement"], hours: 200)
    add("104", "Remove the old payment form", state: state("closed", "closed", "completed"), comments: 2, hours: 300)
    add("98", "Support coupons on gift cards", state: state("closed", "closed", "not_planned"), hours: 500)
    add("ENG-42", "Retry failed webhooks with a backoff", tracker: "linear", state: state("open", "In Progress"),
        assignees: ["avery"], labels: ["reliability"], comments: 1, hours: 5, project: 1)
    add("ENG-39", "Document the release steps", tracker: "linear", state: state("open", "Todo"), hours: 90, project: 1)
    comments["128"] = [
      comment("c1", "riley", "I can reproduce this on the second renewal, not the first.", hours: 40),
      comment("c2", "sam", "The token is replaced before the basket is saved:\n\n```swift\nsession.renew()\nbasket.save()  // too late\n```", hours: 26),
      comment("c4", "sam", (1...14).map { "Step \($0): renew the session and watch the basket." }.joined(separator: "\n\n"), hours: 20),
      comment("c3", "avery", "Saving first fixes it for me. See #119 for a related rounding problem.", hours: 2),
    ]
    comments["ENG-42"] = [comment("l1", "riley", "Start at one second and double it.", hours: 6, reactions: false)]
  }

  private func comment(_ id: String, _ author: String, _ body: String, hours: Double, reactions: Bool = true) -> JSON {
    let found: JSON = id == "c3"
      ? [["content": "thumbs-up", "count": 2, "actors": ["sam", "riley"], "viewerHasReacted": false]] : []
    return JSON.object([:]).adding([
      "id": JSON(id), "author": person(author), "body": JSON(body), "createdAt": ago(hours), "url": .null,
      "reactions": reactions ? found : .null,
    ])
  }

  private func refused(_ detail: String) -> Error { ConnectionError.rejected(["detail": JSON(detail)]) }

  func answer(_ method: String, _ input: JSON, _ server: Server) async throws -> JSON {
    switch method {
    case "server.getConfig":
      return ["environment": ["capabilities": Self.mode == "old" ? [:] : ["issues": true, "issueLinkedThreads": true]]]
    case "issues.linkedThreads":
      guard let connection = server.connection else { throw OfflineError(machine: server.name) }
      return try await connection.call(method, input)
    case "issueTrackers.list":
      return ["trackers": [], "bindings": [:]]
    default: break
    }
    try await Task.sleep(for: .milliseconds(Self.mode == "slow" ? 5000 : 120))
    if Self.mode == "down" { throw refused("The tracker did not answer. Try again in a moment.") }
    let writes = ["issues.create", "issues.comment", "issues.update", "issues.setState", "issues.react"]
    if Self.mode == "refuse" && writes.contains(method) { throw refused("Your account may not change this repository.") }
    switch method {
    case "issues.list": return list(input)
    case "issues.detail":
      guard let issue = find(input) else { throw refused("There is no such issue.") }
      return detail(issue)
    case "issues.comments":
      return ["comments": [comment("c0", "sam", "This started after the last update.", hours: 60)], "nextCursor": .null]
    case "issues.candidates":
      let labels = ["bug", "checkout", "customer", "documentation", "enhancement", "performance", "search"]
      return [
        "labels": .array(labels.map { ["name": JSON($0), "color": "8a8a8a"] }),
        "assignees": .array(["avery", "riley", "sam"].map { (login: String) -> JSON in ["id": JSON("id-\(login)"), "login": JSON(login), "name": .null, "avatarUrl": .null] }),
        "truncated": false,
      ]
    case "issues.templates":
      return [
        "templates": [[
          "key": "bug", "name": "Bug report", "about": "Something is wrong", "title": "",
          "body": "## What happened\n\n## What you expected\n", "labels": ["bug"], "assignees": [],
        ]],
        "blankIssuesEnabled": true,
      ]
    case "issues.create":
      let key = "129"
      add(key, input.text("title"), author: "avery", assignees: input.items("assignees").compactMap(\.string).map(name),
          labels: input.items("labels").compactMap(\.string), hours: 0)
      issues[issues.count - 1]["body"] = input["body"] ?? ""
      return ["key": JSON(key), "displayKey": JSON("#\(key)"), "url": JSON("https://github.com/\(repository)/issues/\(key)")]
    case "issues.comment":
      change(input) { issue in
        let key = issue["key"]?.string ?? ""
        comments[key, default: []].append(comment("new\(comments[key]?.count ?? 0)", "avery", input.text("body"), hours: 0))
        issue["commentCount"] = .number(Double((issue["commentCount"]?.int ?? 0) + 1))
      }
      return [:]
    case "issues.update":
      change(input) { issue in
        if let title = input["title"] { issue["title"] = title }
        if let body = input["body"] { issue["body"] = body }
        if let labels = input["labels"]?.array { issue["labels"] = .array(labels.compactMap(\.string).map(label)) }
        if let assignees = input["assignees"]?.array { issue["assignees"] = .array(assignees.compactMap(\.string).map { person(name($0)) }) }
      }
      return [:]
    case "issues.setState":
      change(input) { issue in
        let wanted = input.text("state")
        issue["state"] = states(issue).first { $0.text("name") == wanted } ?? issue["state"] ?? .null
        issue["closedAt"] = issue["state"]?.text("category") == "closed" ? ago(0) : .null
      }
      return [:]
    case "issues.react":
      for (key, list) in comments {
        comments[key] = list.map { item in
          guard item.text("id") == input.text("subjectId") else { return item }
          let others = item.items("reactions").filter { $0.text("content") != input.text("content") }
          let mine: JSON = ["content": input["content"] ?? "", "count": 1, "actors": [], "viewerHasReacted": true]
          return item.adding(["reactions": .array(others + (input.has("reacted") ? [mine] : []))])
        }
      }
      return [:]
    default: throw refused("Not made up: \(method)")
    }
  }

  private func name(_ id: String) -> String { id.hasPrefix("id-") ? String(id.dropFirst(3)) : id }

  private func find(_ input: JSON) -> [String: JSON]? { issues.first { $0["key"]?.string == input.text("key") } }

  private func change(_ input: JSON, _ change: (inout [String: JSON]) -> Void) {
    guard let index = issues.firstIndex(where: { $0["key"]?.string == input.text("key") }) else { return }
    change(&issues[index])
    issues[index]["updatedAt"] = ago(0)
  }

  private func states(_ issue: [String: JSON]) -> [JSON] {
    issue["tracker"] == "linear"
      ? [state("open", "Todo"), state("open", "In Progress"), state("closed", "Done", "completed"), state("closed", "Canceled", "canceled")]
      : [state("open", "open"), state("closed", "completed", "completed"), state("closed", "not planned", "not_planned")]
  }

  private func capabilities(_ kind: String) -> JSON {
    let github = kind == "github"
    return [
      "create": true, "edit": true, "comment": true, "labels": true, "assignees": true, "reactions": .bool(github),
      "templates": .bool(github), "linkedPullRequests": .bool(github), "events": true, "search": .bool(github),
    ]
  }

  private func list(_ input: JSON) -> JSON {
    if Self.mode == "none" { return ["viewers": [:], "trackers": [], "entries": [], "errors": [], "nextCursors": [:]] }
    let excluded = Set(input.items("excludeProjectIds").compactMap(\.string))
    let query = input.text("query").lowercased()
    var found = issues.filter { issue in
      let state = issue["state"]?.text("category") ?? ""
      if input.text("state") != "all" && state != input.text("state") { return false }
      if excluded.contains(issue["projectId"]?.string ?? "") { return false }
      if let host = input["host"]?.string, issue["host"]?.string != host { return false }
      let assigned = (issue["assignees"]?.array ?? []).map { $0.text("login") }
      switch input.text("involvement") {
      case "assigned" where !assigned.contains("avery"): return false
      case "authored" where issue["author"]?.text("login") != "avery": return false
      case "mentioned" where issue["key"] != "128": return false
      default: break
      }
      if let person = input["assignee"]?.string, !assigned.contains(person) { return false }
      let labels = (issue["labels"]?.array ?? []).map { $0.text("name") }
      if !input.items("labels").compactMap(\.string).allSatisfy(labels.contains) { return false }
      // Only GitHub searches here; Linear rows are narrowed by the app, as with a tracker that can't.
      if !query.isEmpty && issue["tracker"] == "github" && !(issue["title"]?.string ?? "").lowercased().contains(query) { return false }
      return true
    }
    found.sort { ($0["updatedAt"]?.string ?? "") > ($1["updatedAt"]?.string ?? "") }
    // GitHub comes a few at a time, so "Load more" has something to do.
    let cursorKey = "github.com \(repository)"
    let github = found.filter { $0["tracker"] == "github" }
    let from = Int(input["cursors"]?.text(cursorKey) ?? "") ?? 0
    let page = github.dropFirst(from).prefix(4)
    found = Array(page) + (input["cursors"] == nil ? found.filter { $0["tracker"] != "github" } : [])
    let more = from + page.count < github.count
    var trackers: [JSON] = [
      ["tracker": "github", "host": "github.com", "projectCount": 1, "capabilities": capabilities("github"), "configured": true, "detail": .null],
      ["tracker": "linear", "host": "linear.app", "projectCount": 1, "capabilities": capabilities("linear"), "configured": true, "detail": .null],
    ]
    if Self.mode == "unconfigured" {
      found.removeAll { $0["tracker"] == "linear" }
      trackers[1] = [
        "tracker": "linear", "host": "linear.app", "projectCount": 1, "capabilities": .null, "configured": false,
        "detail": "Linear is not connected.",
      ]
    }
    let errors: [JSON] = Self.mode == "partial"
      ? [["projectId": JSON(projects[0].id), "projectTitle": JSON(projects[0].title), "message": "You have no access to this repository."]] : []
    return [
      "viewers": ["github github.com": "avery"], "trackers": .array(trackers), "entries": .array(found.map { .object($0) }),
      "errors": .array(errors), "nextCursors": more ? .object([cursorKey: JSON(String(from + page.count))]) : [:],
    ]
  }

  private func detail(_ issue: [String: JSON]) -> JSON {
    let key = issue["key"]?.string ?? ""
    let linear = issue["tracker"] == "linear"
    var data = issue
    let body = """
      Renewing a session **drops the basket** for anyone who has been on the page for more than an hour.

      ### Steps
      1. Add two products to the basket
      2. Wait for the session to renew
      3. Open the basket

      - [x] Reproduced
      - [ ] Fixed

      | Browser | Affected |
      | --- | --- |
      | Safari | yes |
      | Firefox | yes |
      """
    data["body"] = issue["body"] ?? (key == "128" ? JSON(body) : "")
    data["writable"] = .bool(Self.mode != "readonly")
    data["capabilities"] = capabilities(issue["tracker"]?.string ?? "")
    let may: JSON = .bool(Self.mode != "noaccess")
    data["viewerPermissions"] = ["setState": may, "comment": may, "edit": may, "labels": may, "assignees": may]
    data["states"] = .array(states(issue))
    data["viewer"] = "avery"
    if !linear { data["reactions"] = [] }
    data["comments"] = .array(comments[key] ?? [])
    if key == "128" { data["commentsCursor"] = "older" }
    data["events"] = key == "128"
      ? [
        ["id": "e1", "kind": "labeled", "actor": person("riley"), "createdAt": ago(50), "detail": "bug", "reference": .null],
        ["id": "e2", "kind": "assigned", "actor": person("sam"), "createdAt": ago(30), "detail": "avery", "reference": .null],
      ] : []
    data["linkedPullRequests"] = key == "128"
      ? [[
        "repository": JSON(repository), "number": 131, "title": "Save the basket before renewing the session",
        "url": JSON("https://github.com/\(repository)/pull/131"), "state": "open", "isDraft": true, "closesIssue": true,
      ]] : []
    return .object(data)
  }
}
