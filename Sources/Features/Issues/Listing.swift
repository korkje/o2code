import Foundation
import T3Kit

// The rules of T3's issue list: client-runtime/src/issueList.ts.

nonisolated struct Filters: Codable, Hashable, Sendable {
  var who = "all"
  var status = "open"
  var machine = ""
  /// Projects left out, as `projectKey`.
  var hidden: [String] = []
  var host = ""
  var search = ""
  var labels: [String] = []
  var assignee = ""
  var sort = "updated"

  static func projectKey(_ server: String, _ project: String) -> String { "\(server) \(project)" }

  /// A pasted wall of text searches by its start rather than failing the server's limit of 200.
  static func query(_ typed: String) -> String {
    var units = Array(typed.trimmingCharacters(in: .whitespacesAndNewlines).utf16)
    if units.count > 200 {
      // Never half of a character written as two units.
      units.removeSubrange((UTF16.isTrailSurrogate(units[200]) ? 199 : 200)...)
    }
    return String(decoding: units, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// What one server is asked. Nil when every project it has is hidden, so it is not read at all.
  func input(server: String, projects: [String]) -> JSON? {
    let excluded = projects.filter { hidden.contains(Filters.projectKey(server, $0)) }
    if !projects.isEmpty && excluded.count == projects.count { return nil }
    let query = Filters.query(search)
    return JSON.object([:]).adding([
      "state": JSON(status), "sort": JSON(sort), "limit": 50,
      "involvement": who == "all" ? .null : JSON(who),
      "excludeProjectIds": excluded.isEmpty ? .null : .array(excluded.map { JSON($0) }),
      "host": host.isEmpty ? .null : JSON(host),
      "query": query.isEmpty ? .null : JSON(query),
      "labels": labels.isEmpty ? .null : .array(labels.prefix(20).map { JSON($0) }),
      "assignee": assignee.isEmpty ? .null : JSON(assignee),
    ])
  }

  /// The labels and person picked that the listed scopes no longer offer, so they can still be taken off.
  func unoffered(labels offered: [String], people: [String]) -> (labels: [String], assignee: String) {
    (labels.filter { !offered.contains($0) }, people.contains(assignee) ? "" : assignee)
  }

  var suggestedName: String { who == "assigned" ? "Issues Assigned to Me" : "View name" }
}

nonisolated struct SavedView: Codable, Hashable, Identifiable, Sendable {
  var name: String
  var filters: Filters
  var id: String { name }

  static func list(_ stored: String) -> [SavedView] { (try? JSONDecoder().decode([SavedView].self, from: Data(stored.utf8))) ?? [] }
  static func store(_ views: [SavedView]) -> String {
    (try? JSONEncoder().encode(views)).map { String(decoding: $0, as: UTF8.self) } ?? ""
  }

  /// Why a view can't be given this name, or nil. `editing` is the view being renamed.
  static func refusal(_ name: String, in views: [SavedView], editing: String? = nil) -> String? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { return "Give the view a name." }
    if views.contains(where: { $0.name != editing && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
      return "A view with this name already exists."
    }
    return nil
  }
}

nonisolated struct ProjectError: Hashable, Sendable {
  var project: String
  var title: String
  var message: String
}

/// A repository or team that a listing covered.
nonisolated struct ScopeName: Hashable, Sendable {
  var project: String
  var tracker: String
  var host: String
  var scope: String
}

nonisolated struct ListAnswer: Sendable {
  /// Tells one reading from the next, even when they say the same.
  var id = UUID()
  var trackers: [Tracker]
  var entries: [Issue]
  var errors: [ProjectError]
  var cursors: [String: String]
  var scopes: [ScopeName]?
  var saved: Bool

  init(_ data: JSON, server: String) {
    trackers = data.items("trackers").map(Tracker.init)
    entries = data.items("entries").compactMap { Issue($0, server: server) }
    errors = data.items("errors").map {
      ProjectError(project: $0.text("projectId"), title: $0.text("projectTitle"), message: $0.text("message"))
    }
    cursors = (data["nextCursors"]?.object ?? [:]).compactMapValues(\.string)
    scopes = data["scopes"]?.array?.map {
      ScopeName(project: $0.text("projectId"), tracker: $0.text("tracker"), host: $0.text("host"), scope: $0.text("scope"))
    }
    saved = data.has("saved")
  }
}

nonisolated enum Fetched: Sendable {
  case answer(ListAnswer)
  case failure(String)
}

/// One server's rows, with any further pages laid over the first.
nonisolated struct IssuePage: Sendable {
  /// Which listing the pages belong to; another one starts over.
  var list: String
  var answer: ListAnswer
  var entries: [Issue]
  var errors: [ProjectError]
  /// What further pages reported, each beside the cursors it was asked to carry on.
  var moreErrors: [(asked: [String], errors: [ProjectError])] = []
  var cursors: [String: String]
  /// Why "Load more" last failed for each cursor it asked for, so only that tracker says so.
  var moreFailures: [String: String] = [:]
  /// The last "Load more" failed, whole or for a scope that keeps its cursor: only a retry asks again.
  var moreFailed = false
  /// How many pages "Load more" laid over the first, per cursor.
  var depth: [String: Int] = [:]
  /// A newer first page these rows are being read again under.
  var rereading: ListAnswer?

  init(_ answer: ListAnswer, list: String) {
    self.list = list
    self.answer = answer
    entries = answer.entries
    errors = answer.errors
    cursors = answer.cursors
  }

  /// The cursors of one tracker host, so its "Load more" leaves the others where they are.
  static func cursors(_ cursors: [String: String], host: String) -> [String: String] {
    cursors.filter { $0.key.hasPrefix("\(host) ") }
  }

  func moreFailure(host: String) -> String? { IssuePage.cursors(moreFailures, host: host).sorted { $0.key < $1.key }.first?.value }

  /// Lays the next page over the rows held; a failure keeps them and says why.
  func continued(_ next: Fetched, asked: [String: String]? = nil) -> IssuePage {
    let asked = asked ?? cursors
    var page = self
    guard case .answer(let next) = next else {
      if case .failure(let message) = next { for key in asked.keys { page.moreFailures[key] = message } }
      page.moreFailed = true
      return page
    }
    page.moreErrors = moreErrors.filter { more in !more.asked.contains { asked[$0] != nil } }
    if !next.errors.isEmpty { page.moreErrors.append((Array(asked.keys), next.errors)) }
    page.entries = IssuePage.merged(entries, next.entries)
    page.errors = answer.errors + page.moreErrors.flatMap(\.errors)
    page.cursors = cursors.filter { asked[$0.key] == nil }.merging(next.cursors) { $1 }
    page.moreFailures = moreFailures.filter { asked[$0.key] == nil }
    // A scope that failed keeps its cursor, so the page failed although the request answered.
    page.moreFailed = !next.errors.isEmpty
    for key in asked.keys { page.depth[key, default: 0] += 1 }
    return page
  }

  /// A page covers only the scopes it was asked about, so other rows stay; a repeated one is replaced.
  static func merged(_ held: [Issue], _ page: [Issue]) -> [Issue] {
    if held.isEmpty { return page }
    if page.isEmpty { return held }
    var rows = [Issue]()
    var places = [String: Int]()
    for entry in held + page {
      let key = [entry.ref.project, entry.ref.host, entry.ref.scope.lowercased(), entry.ref.key].joined(separator: "\0")
      if let place = places[key] {
        rows[place] = entry
      } else {
        places[key] = rows.count
        rows.append(entry)
      }
    }
    return IssuePage.sorted(rows, by: "updated")
  }

  /// Newest first by the date the trackers were asked to sort on; equal dates keep their order.
  static func sorted(_ rows: [Issue], by sort: String) -> [Issue] {
    rows.enumerated().sorted { a, b in
      let left = sort == "created" ? a.element.createdAt : a.element.updatedAt
      let right = sort == "created" ? b.element.createdAt : b.element.updatedAt
      return left == right ? a.offset < b.offset : left > right
    }.map(\.element)
  }

  /// A new first page of the same listing keeps showing the pages held, marked `rereading`, until
  /// `reread` has read as deep again under it; another listing starts over.
  static func hold(_ answers: [(String, ListAnswer)], _ pages: [String: IssuePage], lists: [String: String] = [:]) -> [String: IssuePage] {
    var next = [String: IssuePage]()
    for (server, answer) in answers {
      let list = lists[server] ?? ""
      guard var previous = pages[server], previous.list == list else {
        next[server] = IssuePage(answer, list: list)
        continue
      }
      if previous.answer.id != answer.id {
        if previous.depth.isEmpty { previous = IssuePage(answer, list: list) } else { previous.rereading = answer }
      }
      next[server] = previous
    }
    return next
  }

  /// Applies a settled "Load more" against the first pages there are now.
  static func apply(
    _ pages: [String: IssuePage], server: String, from: IssuePage, result: Fetched, asked: [String: String]
  ) -> [String: IssuePage] {
    guard var current = pages[server], current.list == from.list, current.rereading == nil else { return pages }
    var updated = pages
    if current.answer.id == from.answer.id {
      // Only while the cursors asked for still stand where they did.
      guard asked.allSatisfy({ current.cursors[$0.key] == $0.value }) else { return pages }
      current = current.continued(result, asked: asked)
      updated[server] = current
    } else if case .answer = result {
      // A refresh replaced the first page before "Load more" answered: keep the page under the one it
      // continued, so `hold` reads as deep again under the new one.
      updated[server] = from.continued(result, asked: asked)
    }
    return updated
  }

  /// Reads the pages "Load more" had reached again under the newer first page, so they show what changed.
  nonisolated(nonsending) func reread(_ load: ([String: String]) async -> Fetched) async -> IssuePage {
    guard let rereading else { return self }
    var next = IssuePage(rereading, list: list)
    while true {
      let asked = next.cursors.filter { (next.depth[$0.key] ?? 0) < (depth[$0.key] ?? 0) }
      if asked.isEmpty { return next }
      next = next.continued(await load(asked), asked: asked)
      if !next.moreFailures.isEmpty { return next }
    }
  }
}

nonisolated struct IssueGroup: Identifiable, Sendable {
  var tracker: Tracker
  var rows: [Issue] = []
  var errors: [(server: String, error: ProjectError)] = []
  /// The servers with more to load from this tracker.
  var more: [String] = []
  var id: String { tracker.key }
}

/// A project as the list rules need it.
nonisolated struct ProjectName: Hashable, Sendable {
  var server: String
  var id: String
  var title: String
  var path: String
  /// Host and path, such as github.com/owner/name.
  var repository: String?
}

nonisolated enum Listing {
  private static func scopeKey(_ host: String, _ scope: String) -> String { "\(host) \(scope)".lowercased() }

  static func groups(
    _ held: [(server: String, page: IssuePage)], query: String, projects: [ProjectName], sort: String = "updated"
  ) -> [IssueGroup] {
    var groups = [String: IssueGroup]()
    var order = [String]()
    var listed = Set<String>()
    // A saved list can be weeks old, so it adds nothing to a scope that another server answered.
    let answered = Set(held.filter { !$0.page.answer.saved }.flatMap { _, page in
      page.answer.scopes?.map { scopeKey($0.host, $0.scope) } ?? page.answer.entries.map { scopeKey($0.ref.host, $0.ref.scope) }
    })
    var reported = [String: String]()
    let needle = query.lowercased()
    for (server, page) in held {
      for tracker in page.answer.trackers {
        if groups[tracker.key] == nil {
          groups[tracker.key] = IssueGroup(tracker: tracker)
          order.append(tracker.key)
        }
        if groups[tracker.key]?.tracker.configured == false && tracker.configured { groups[tracker.key]?.tracker = tracker }
        if !IssuePage.cursors(page.cursors, host: tracker.host).isEmpty { groups[tracker.key]?.more.append(server) }
      }
      for entry in page.entries {
        let key = Tracker.key(entry.ref.tracker, entry.ref.host)
        guard let group = groups[key], !(page.answer.saved && answered.contains(scopeKey(entry.ref.host, entry.ref.scope))) else { continue }
        // A tracker that cannot search is narrowed here instead.
        if !needle.isEmpty && !group.tracker.searches
          && !entry.title.lowercased().contains(needle) && !entry.displayKey.lowercased().contains(needle) { continue }
        // Servers holding the same repository answer the same issue; the first one keeps it.
        if listed.insert(entry.url.isEmpty ? entry.ref.panelValue : entry.url).inserted { groups[key]?.rows.append(entry) }
      }
      for error in page.errors {
        let repository = projects.first { $0.server == server && $0.id == error.project }?.repository
        let host = repository?.split(separator: "/").first.map { $0.lowercased() }
        let key = order.first { groups[$0]?.tracker.host.lowercased() == host } ?? order.first
        let reportedKey = "\(repository ?? error.title)\n\(error.message)"
        // One server can fail a repository's scopes separately, such as a fork and its upstream.
        guard let key, reported[reportedKey, default: server] == server else { continue }
        reported[reportedKey] = server
        groups[key]?.errors.append((server, error))
      }
    }
    return order.sorted().compactMap { key in
      guard var group = groups[key] else { return nil }
      let rows = group.rows
      group.rows = IssuePage.sorted(rows, by: sort)
      return group
    }
  }

  /// The scopes whose labels and people a filter offers, each reached through one project.
  static func filterScopes(_ held: [(server: String, page: IssuePage)], projects: [ProjectName]) -> [(server: String, scope: ScopeName)] {
    var scopes = [(server: String, scope: ScopeName)]()
    // A repository's scope is the same on every server. A bound tracker's is not: two accounts may both
    // have a team called ENG, so those are deduplicated per server only.
    var fromRepository = Set<ScopeName>()
    for (server, page) in held {
      // Offering a saved scope would ask its tracker before the list has answered.
      if page.answer.saved { continue }
      for project in projects where project.server == server {
        guard let repository = project.repository, let slash = repository.firstIndex(of: "/") else { continue }
        let host = repository[..<slash].lowercased()
        let scope = String(repository[repository.index(after: slash)...])
        guard let tracker = page.answer.trackers.first(where: { $0.host.lowercased() == host }),
          tracker.configured, !tracker.capabilities.isNull,
          !scopes.contains(where: { $0.scope.scope.lowercased() == scope.lowercased() && $0.scope.host == host })
        else { continue }
        let name = ScopeName(project: project.id, tracker: tracker.kind, host: host, scope: scope)
        fromRepository.insert(name)
        scopes.append((server, name))
      }
      // A tracker bound in settings is no repository's; the answer names its scope, matched or not.
      // Older servers do not, so their rows stand in.
      let covered = page.answer.scopes
        ?? page.entries.map { ScopeName(project: $0.ref.project, tracker: $0.ref.tracker, host: $0.ref.host, scope: $0.ref.scope) }
      for name in covered {
        let host = name.host.lowercased()
        guard let tracker = page.answer.trackers.first(where: { $0.kind == name.tracker && $0.host.lowercased() == host }),
          tracker.configured, tracker.capabilities.has("labels") || tracker.capabilities.has("assignees")
        else { continue }
        // An answer names each scope once per account; rows standing in for one repeat.
        let repeated = scopes.contains {
          (fromRepository.contains($0.scope) || (page.answer.scopes == nil && $0.server == server))
            && $0.scope.scope.lowercased() == name.scope.lowercased() && $0.scope.host.lowercased() == host
        }
        if !repeated { scopes.append((server, name)) }
      }
    }
    return scopes
  }

  /// One choice per project, told apart by machine and then folder when titles repeat.
  static func projectChoices(_ projects: [ProjectName], machines: [String: String]) -> [ProjectName] {
    func distinct(_ projects: [ProjectName], _ suffix: (ProjectName) -> String) -> [ProjectName] {
      let counts = Dictionary(projects.map { ($0.title, 1) }, uniquingKeysWith: +)
      return projects.map { project in
        var project = project
        if counts[project.title, default: 0] > 1 { project.title += " · \(suffix(project))" }
        return project
      }
    }
    let byMachine = distinct(projects) { machines[$0.server] ?? $0.server }
    return distinct(byMachine) { $0.path }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }
}
