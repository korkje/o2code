import Foundation
import O2Core
import SwiftUI
import T3Kit

/// What an open issue shows and what is being done to it.
@Observable final class IssueModel {
  let ref: IssueRef
  var server: Server?
  private(set) var data: JSON = .null
  private(set) var linkedThreads: [JSON] = []
  private(set) var loading = true
  private(set) var outdated = false
  var problem: String?
  /// Something the person asked for that did not happen; reading again would not repeat it.
  var failure: String?
  private(set) var saving = false
  var older = OlderComments()
  private(set) var loadingOlder = false
  private(set) var olderFailed = false
  var choosing: Choosing?
  var picks = Picks()
  /// Sections closed by hand, and long comments shown whole.
  var closed = Set<String>()
  var unclipped = Set<String>()
  func isOpen(_ section: String) -> Bool { !closed.contains(section) }
  func fold(_ section: String) { if closed.remove(section) == nil { closed.insert(section) } }
  /// The issue's reference with the host it was read from, where its own names none.
  var runsReference: JSON {
    guard ref.host.isEmpty, let host = data["host"]?.string, !host.isEmpty else { return ref.issue }
    return ref.issue.adding(["host": JSON(host)])
  }

  enum Choosing: String, Identifiable {
    case labels = "Labels", assignees = "Assignees"
    var id: String { rawValue }
  }

  init(_ ref: IssueRef) { self.ref = ref }

  var access: WriteAccess { WriteAccess(data) }
  var comments: [JSON] { older.comments(for: data) }
  var state: IssueState { IssueState(data["state"] ?? .null) }
  var url: String { data["url"]?.string ?? Known.shared[ref]?.url ?? "" }
  var displayKey: String { data["displayKey"]?.string ?? Known.shared[ref]?.displayKey ?? ref.key }
  var title: String { data["title"]?.string ?? Known.shared[ref]?.title ?? "" }
  var draftKey: String { Drafts.key(ref.server, url) }
  var labels: [IssueLabel] { data.items("labels").compactMap(IssueLabel.init) }
  var assignees: [Person] { data.items("assignees").compactMap(Person.init) }
  /// The repository's web page, so that `#12` can be followed.
  var repositoryPage: URL? {
    guard !TrackerKind.isStandalone(ref.tracker) else { return nil }
    return data.webURL?.deletingLastPathComponent().deletingLastPathComponent()
  }

  func load(refresh: Bool = false) async {
    guard let server else {
      loading = false
      return
    }
    loading = true
    defer { if !Task.isCancelled { loading = false } }
    let abilities = await Tracking.shared.readAbilities(of: server)
    outdated = abilities?.issues == false
    if outdated { return }
    do {
      let detail = try await Tracking.shared.call("issues.detail", refresh ? ref.input.adding(["refresh": true]) : ref.input, on: server)
      try Task.checkCancellation()
      // A read that worked makes the older pages stale.
      if refresh || detail != data { older.refreshed() }
      olderFailed = false
      data = detail
      problem = nil
      Known.shared.add(ref, url: detail.text("url"), displayKey: detail.text("displayKey"), title: detail.text("title"))
    } catch {
      if !Task.isCancelled { problem = explain(error) }
      return
    }
    if abilities?.linkedThreads == true, let found = try? await Tracking.shared.call("issues.linkedThreads", ref.issue, on: server) {
      linkedThreads = found.items("threads")
    }
  }

  func loadOlder() async {
    guard !loadingOlder, !loading, let cursor = older.cursor(for: data) else { return }
    loadingOlder = true
    defer { loadingOlder = false }
    let reads = older.reads
    do {
      let page = try await Tracking.shared.call("issues.comments", ref.input.adding(["cursor": JSON(cursor)]), on: server)
      older.add(page, for: data, asked: reads)
      olderFailed = false
    } catch { olderFailed = true }
  }

  /// One change to the tracker, then a fresh read. False when it did not happen.
  @discardableResult func write(_ method: String, _ fields: [String: JSON], failed: String) async -> Bool {
    guard !saving else { return false }
    saving = true
    defer { saving = false }
    do {
      _ = try await Tracking.shared.call("issues." + method, ref.input.adding(fields), on: server)
    } catch {
      failure = "\(failed). \(explain(error))"
      return false
    }
    failure = nil
    await load(refresh: true)
    Tracking.shared.generation += 1
    return true
  }

  func comment(_ drafts: Drafts = .shared) async {
    let key = draftKey
    guard let draft = drafts.beginPost(key) else { return }
    let audiences = data.has("commentAudiences")
    let sent = await write(
      "comment", ["body": JSON(draft.body), "audience": audiences ? JSON(draft.audience) : .null], failed: "The comment could not be posted")
    drafts.finishPost(key, sent: sent)
  }

  func saveEdit(_ drafts: Drafts = .shared) async {
    let key = draftKey
    let draft = drafts[edit: key]
    var fields = [String: JSON]()
    if let title = draft.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title != data.text("title") {
      fields["title"] = JSON(String(title.prefix(1024)))
    }
    if let body = draft.body, body != data.text("body") { fields["body"] = JSON(body) }
    if fields.isEmpty { return drafts[edit: key] = Drafts.Edit() }
    if await write("update", fields, failed: "The issue could not be updated") { drafts[edit: key] = Drafts.Edit() }
  }

  /// Picks made in a picker become one write when it closes.
  func writePicks(_ choosing: Choosing) {
    let held = choosing == .labels ? labels.map(\.name) : assignees.map(\.login)
    let write = picks.write(held: held)
    picks = Picks()
    guard let write else { return }
    let field = choosing == .labels ? "labels" : "assignees"
    Task {
      await self.write("update", [field: .array(write.map { JSON($0) })], failed: "Could not change \(field)")
    }
  }

  func quote(_ text: String, drafts: Drafts = .shared) {
    var draft = drafts[comment: draftKey]
    guard !draft.posting else { return }
    let quoted = text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n") + "\n\n"
    draft.body += (draft.body.isEmpty || draft.body.hasSuffix("\n\n") ? "" : "\n\n") + quoted
    drafts[comment: draftKey] = draft
  }
}

/// What has been read about issues, for the menu bar and tabs that only have a reference.
@Observable final class Known {
  static let shared = Known()
  private var issues = [IssueRef: (url: String, displayKey: String, title: String)]()

  subscript(ref: IssueRef) -> (url: String, displayKey: String, title: String)? { issues[ref] }

  func add(_ ref: IssueRef, url: String, displayKey: String, title: String) {
    guard issues[ref]?.url != url || issues[ref]?.title != title else { return }
    issues[ref] = (url, displayKey, title)
  }
}
