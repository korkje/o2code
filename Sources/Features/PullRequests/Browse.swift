import Foundation
import T3Kit

nonisolated struct Filters: Hashable, Codable {
  var machine = ""
  var project = ""
  var state = "open"
  var involvement = "all"
  var draft = ""
  var review = ""
  var checks = ""
  var author = ""
  var labels = ""
  var search = ""
  var host = ""

  var input: JSON {
    var fields = ["draft": draft, "review": review, "checks": checks, "author": author]
    var words = [String]()
    var included = [[String]]()
    var excluded = [String]()
    var login: String?
    let ignored = "archived assignee base closed commenter comments created head in interactions involves language linked mentions merged milestone no org project reactions repo review-involves review-requested reviewed-by sort state team team-review-requested team-review-requested-user updated user user-review-requested".split(separator: " ")
    for match in search.matches(of: /(?:[^\s"]|"[^"]*")+/) {
      let token = String(match.output)
      let plain = token.replacingOccurrences(of: "\"", with: "")
      guard let qualifier = token.firstMatch(of: /^(-?)([a-zA-Z][\w-]*):(.+)$/) else { words.append(plain); continue }
      let neg = !qualifier.1.isEmpty
      let key = qualifier.2.lowercased()
      let value = qualifier.3.replacingOccurrences(of: "\"", with: "")
      let lower = value.lowercased()
      switch key {
      case "author":
        if !neg {
          let name = lower == "@me" ? value : String(value.dropFirst(value.hasPrefix("@") ? 1 : 0))
          if let previous = login, previous.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@")) != name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "@")) {
            login = ""
          } else { login = name }
        }
      case "draft":
        if ["true","false"].contains(lower) { fields["draft"] = (lower == "true") != neg ? "only" : "hide" }
        else { words.append(plain) }
      case "is": if lower == "draft" { fields["draft"] = neg ? "hide" : "only" }
      case "review":
        let mapped = ["required": "review-required", "changes_requested": "changes-requested"][lower] ?? lower
        if !["approved","changes-requested","review-required","none"].contains(mapped) { words.append(plain) }
        else if !neg { fields["review"] = mapped }
      case "status", "checks":
        if key == "status", lower == "pending" { continue }
        let mapped = ["success": "passing", "failure": "failing"][lower] ?? lower
        if !["passing","failing"].contains(mapped) { words.append(plain) }
        else if !neg { fields["checks"] = mapped }
      default:
        if ignored.contains(Substring(key)) || (key == "type" && lower == "pr") { continue }
        if value.hasPrefix("/") { words.append(plain); continue }
        let group = qualifier.3.matches(of: /(?:[^,"]|"[^"]*")+/).compactMap { part -> String? in
          let item = part.output.replacingOccurrences(of: "\"", with: "").bounded
          guard !item.isEmpty else { return nil }
          return key == "label" || item.contains(":") ? item : "\(qualifier.2):\(item)".bounded
        }
        if neg { excluded += group } else if !group.isEmpty { included.append(group) }
      }
    }
    if let login { fields["author"] = login }
    included += labels.split(separator: ",").map { [String($0).bounded] }.filter { !$0[0].isEmpty }
    var filters = fields.compactMapValues { $0.bounded.isEmpty ? nil : JSON($0.bounded) }
    if !included.isEmpty { filters["labels"] = .array(included.prefix(10).map { .array($0.prefix(10).map(JSON.string)) }) }
    if !excluded.isEmpty { filters["excludedLabels"] = .array(excluded.prefix(10).map(JSON.string)) }
    let text = words.joined(separator: " ").bounded
    var input: JSON = ["state": JSON(state), "involvement": JSON(involvement), "limit": 99]
    if !filters.isEmpty { input = input.adding(["filters": .object(filters)]) }
    if !project.isEmpty { input = input.adding(["projectId": JSON(project)]) }
    if !host.isEmpty { input = input.adding(["host": JSON(host)]) }
    if !text.isEmpty { input = input.adding(["query": JSON(text)]) }
    return input
  }
}

private nonisolated extension String {
  var bounded: String {
    var result = trimmingCharacters(in: .whitespacesAndNewlines)
    if result.utf16.count > 200 {
      result = String(result.prefix(200))
      while result.utf16.count > 200 { result.removeLast() }
    }
    return result
  }
}

/// A named set of filters, kept on this Mac.
nonisolated struct SavedView: Codable, Hashable, Identifiable {
  var id: String { name }
  var name: String
  var filters: Filters
  var sort: Ordering?

  static func list(_ stored: String) -> [SavedView] { (try? JSONDecoder().decode([SavedView].self, from: Data(stored.utf8))) ?? [] }
  static func store(_ views: [SavedView]) -> String { (try? JSONEncoder().encode(views)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
}

nonisolated enum Ordering: String, CaseIterable, Codable {
  case ready = "Merge Readiness", blocked = "Blocked on Me", updated = "Recently Updated"
  case newest = "Newest Shown", oldest = "Oldest Shown", largest = "Largest Shown", smallest = "Smallest Shown"
}

nonisolated struct Entry: Identifiable {
  let id: Request
  let data: JSON
  let group: String
  let updated: Date
  let created: Date?
  let ready: Int
  let blocked: Int
  var added: Int
  var removed: Int
  var size: Double { Double(added) + Double(removed) }
  var measured: Bool

  init?(_ row: JSON, server: String, viewers: JSON?, role: String) {
    guard let ref = Request(row, server: server) else { return nil }
    id = ref
    data = row
    let viewer = row["viewer"]?.string ?? viewers?[ref.host]?.string ?? ""
    let mine = !viewer.isEmpty && viewer.lowercased() == row["author"]?.text("login").lowercased()
    group = role == "authored" || mine ? "Authored" : role == "reviewing" || row.has("viewerReviewRequested") ? "Review requested" : "Others"
    updated = row["updatedAt"]?.date ?? .distantPast
    created = row["createdAt"]?.date
    added = row["additions"]?.int ?? 0
    removed = row["deletions"]?.int ?? 0
    measured = added > 0 || removed > 0
    let conflict = row.text("mergeability") == "conflicting"
    let open = row.text("state") == "open"
    let draft = row.has("isDraft")
    let passing = row.text("checksState") == "passing"
    let approved = row.text("reviewDecision") == "approved"
    ready = conflict ? 4 : !open ? 3 : draft || !passing ? 2 : approved ? 0 : 1
    if !open { blocked = 6 }
    else if group != "Authored" || conflict { blocked = 0 }
    else if row.text("reviewDecision") == "changes-requested" { blocked = 1 }
    else if row.text("checksState") == "failing" { blocked = 2 }
    else if draft { blocked = 3 }
    else { blocked = passing && approved ? 5 : 4 }
  }

  /// How well a row answers a search, best first (scorePullRequestMatch).
  func score(_ query: String) -> Int {
    func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    let needle = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
    if needle.isEmpty { return 0 }
    if String(id.number) == (needle.hasPrefix("#") ? String(needle.dropFirst()) : needle) { return 100 }
    let title = fold(data.text("title"))
    let terms = needle.split(whereSeparator: \.isWhitespace)
    if title == needle { return 90 }
    if title.contains(needle) { return 80 }
    if terms.count > 1 && terms.allSatisfy({ title.contains($0) }) { return 70 }
    if fold(data.text("headBranch")).contains(needle) { return 60 }
    if fold(data["author"]?.text("login") ?? "").contains(needle) { return 50 }
    if fold(id.repository).contains(needle) { return 40 }
    return terms.contains { title.contains($0) } ? 30 : 10
  }

  /// A search replaces the two sorts that rank by state with how well each row matches.
  static func ordered(_ rows: [Entry], by sort: Ordering, searching query: String) -> [Entry] {
    guard !query.isEmpty, sort == .ready || sort == .blocked else { return rows.sorted { $0.before($1, by: sort) } }
    // Fold each title once, even when hundreds of rows match.
    return rows.map { (row: $0, score: $0.score(query)) }.sorted {
      $0.score != $1.score ? $0.score > $1.score : $0.row.updated > $1.row.updated
    }.map { $0.row }
  }

  /// The first machine in the list owns a shared URL, regardless of which call finished first.
  static func merged(_ rows: [Entry], machines: [String]) -> [Entry] {
    let order = Dictionary(machines.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
    var seen = Set<String>()
    return rows.sorted { a, b in
      if a.id.server != b.id.server { return (order[a.id.server] ?? .max) < (order[b.id.server] ?? .max) }
      if a.updated != b.updated { return a.updated > b.updated }
      if a.group == b.group { return false }
      return a.group == "Authored" || b.group == "Others"
    }.filter { seen.insert($0.data["url"]?.string ?? $0.id.id).inserted }
  }

  func before(_ other: Entry, by sort: Ordering) -> Bool {
    switch sort {
    case .ready, .largest, .smallest:
      if sort == .ready && ready != other.ready { return ready < other.ready }
      if measured != other.measured { return measured }
      if size != other.size { return sort == .largest ? size > other.size : size < other.size }
    case .newest, .oldest:
      if let created, let date = other.created, created != date { return sort == .newest ? created > date : created < date }
      if (created == nil) != (other.created == nil) { return created != nil }
    case .blocked:
      if group != "Others", blocked != other.blocked { return blocked < other.blocked }
    default: break
    }
    return updated > other.updated
  }
}
