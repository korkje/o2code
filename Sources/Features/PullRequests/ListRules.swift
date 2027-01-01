import Foundation
import O2Core
import T3Kit

/// What an open pull request waits on, in words (pullRequestRowStatus).
nonisolated struct RowStatus: Equatable {
  enum Tone { case plain, good, warning, bad }
  let text: String
  let symbol: String
  var tone = Tone.plain

  init(_ text: String, _ symbol: String, _ tone: Tone = .plain) {
    (self.text, self.symbol, self.tone) = (text, symbol, tone)
  }

  /// Failing checks first, then conflicts, requested changes, a draft, your review, running checks,
  /// a missing review, and last ready or passing. Nil when there is nothing to say.
  init?(_ row: JSON) {
    guard row.text("state") == "open" else { return nil }
    let checks = row.text("checksState"), review = row.text("reviewDecision"), base = row.text("baseBranch")
    if checks == "failing" { self.init("Checks failing", "xmark.circle", .bad) }
    else if row.text("mergeability") == "conflicting" {
      self.init(base.isEmpty ? "Has conflicts" : "Conflicts with \(base)", "exclamationmark.triangle", .bad)
    } else if review == "changes-requested" { self.init("Changes requested", "person.crop.circle.badge.exclamationmark", .warning) }
    else if row.has("isDraft") { self.init("Draft", "pencil.circle") }
    else if row.has("viewerReviewRequested") { self.init("Your review", "eye") }
    else if checks == "pending" { self.init("Checks running", "clock", .warning) }
    else if review == "review-required" { self.init("Review required", "person.crop.circle.badge.clock") }
    else if review == "approved" {
      if checks.isEmpty { self.init("Approved", "person.crop.circle.badge.checkmark", .good) }
      else { self.init("Ready to merge", "checkmark.circle", .good) }
    } else if checks == "passing" { self.init("Checks passing", "checkmark.circle", .good) }
    else { return nil }
  }
}

/// A search the row's own words don't answer was matched by the host in the description.
nonisolated extension Entry {
  func matchedElsewhere(_ query: String) -> Bool { !query.isEmpty && score(query) <= 10 }
}

/// The list's filters and order, as they were left.
nonisolated struct ListChoices: Codable, Equatable {
  var filters = Filters()
  var sort = Ordering.ready

  static func read(_ data: Data?) -> ListChoices {
    data.flatMap { try? JSONDecoder().decode(ListChoices.self, from: $0) } ?? ListChoices()
  }

  var data: Data? { try? JSONEncoder().encode(self) }
}

/// The list reads again on coming back to the app and every five minutes, never twice within ten seconds.
nonisolated enum LiveRefresh {
  static let interval = Duration.seconds(300)
  static let minimum: TimeInterval = 10

  static func due(_ now: Date, last: Date) -> Bool { now.timeIntervalSince(last) >= minimum }
}

nonisolated extension Request {
  /// A pull request address pasted into the search, opened from the project checked out from its repository,
  /// else from any project that can read its host.
  static func pasted(_ text: String, among projects: [(id: String, server: String, repository: String?)]) -> Request? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.contains(where: \.isWhitespace), let url = URL(string: text), let data = parse(url) else { return nil }
    let host = data.text("host").lowercased()
    guard let home = home(of: data, among: projects, beside: nil)
      ?? projects.first(where: { $0.repository?.lowercased().hasPrefix(host + "/") == true }).map({ ($0.id, $0.server) }) else { return nil }
    return Request(data.adding(["projectId": JSON(home.0)]), server: home.1)
  }
}

nonisolated extension SavedView {
  /// Why a view can't be given this name, or nil. `editing` is the view being renamed.
  static func refusal(_ name: String, in views: [SavedView], editing: String? = nil) -> String? {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { return "Give the view a name." }
    if views.contains(where: { $0.name != editing && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
      return "A view with this name already exists."
    }
    return nil
  }

  /// Whether the list has moved on from what the view was saved with. Older views kept no order.
  func differs(_ choices: ListChoices) -> Bool { filters != choices.filters || (sort ?? choices.sort) != choices.sort }
}
