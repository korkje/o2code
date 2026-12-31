import Foundation
import T3Kit
import Testing

@testable import Issues

@Suite struct PresentationTests {
  let states: [JSON] = ["Backlog", "Todo", "In Progress"].map { ["category": "open", "name": JSON($0)] }
    + [["category": "closed", "name": "Done", "closeReason": "completed"], ["category": "closed", "name": "Canceled", "closeReason": "canceled"]]

  private func issue(writable: Bool = true, setState: Bool = true, states offered: [JSON]? = nil) -> JSON {
    [
      "writable": .bool(writable), "state": ["category": "open", "name": "Todo"], "states": .array(offered ?? states),
      "capabilities": [:], "viewerPermissions": ["setState": .bool(setState)],
    ]
  }

  @Test func noStateIsOfferedWhenTheIssueCannotBeMoved() {
    #expect(WriteAccess(issue(setState: false)).states.isEmpty)
    #expect(WriteAccess(issue(writable: false)).states.isEmpty)
    #expect(WriteAccess(issue(), canWrite: false).states.isEmpty)
    #expect(WriteAccess(issue(states: [])).states.isEmpty)
    #expect(WriteAccess(issue()).states.map(\.name) == ["Backlog", "In Progress", "Done", "Canceled"])
  }

  @Test func writingNeedsBothTheTrackerAndTheAccount() {
    let data: JSON = [
      "writable": true, "capabilities": ["comment": true, "edit": false, "reactions": true],
      "viewerPermissions": ["comment": true, "edit": true, "labels": true],
    ]
    let access = WriteAccess(data)
    #expect(access.comment && access.react)
    #expect(!access.edit && !access.labels && !access.assignees)
    let readOnly = WriteAccess(data.adding(["writable": false]))
    #expect(!readOnly.comment && !readOnly.react && readOnly.blocked != nil)
  }

  @Test func eventsReadAsSentences() {
    #expect(Events.sentence("closed", "not_planned") == "closed this as not planned")
    #expect(Events.sentence("closed", nil) == "closed this")
    #expect(Events.sentence("renamed", "New") == "renamed this to “New”")
    #expect(Events.sentence("labeled", "bug") == "added the bug label")
    #expect(Events.sentence("something-new", "x") == "changed this")
  }

  @Test func aTeamKeyAlreadyNamesItsScope() {
    #expect(Keys.display("ENG-12", scope: "ENG") == "ENG-12")
    #expect(Keys.display("#12", scope: "acme/api") == "acme/api #12")
  }

  @Test func closedWithoutBeingDoneLooksDifferent() {
    #expect(IssueState(isOpen: false, name: "Canceled", closeReason: "canceled").isDropped)
    #expect(!IssueState(isOpen: false, name: "Done", closeReason: "completed").isDropped)
    #expect(!IssueState(isOpen: false, name: "closed").isDropped)
  }

  @Test func anUnknownValueNeverHidesTheRest() {
    let answer = ListAnswer([
      "entries": [["title": "No reference"], [
        "projectId": "p", "tracker": "youtrack", "host": "x.example", "scope": "A", "key": "1", "title": "Kept",
        "state": ["category": "weird", "name": "Parked"], "updatedAt": "nonsense",
      ]],
      "trackers": [["tracker": "youtrack", "host": "x.example", "somethingNew": true]],
    ], server: "s")
    #expect(answer.entries.map(\.title) == ["Kept"])
    #expect(answer.entries[0].state.isOpen)
    #expect(answer.trackers[0].name == "youtrack")
  }
}

@Suite struct PickTests {
  @Test func theWholeLabelSetIsWrittenOnceAndNothingWhenPicksCancelOut() {
    var picks = Picks()
    picks.toggle("docs", held: nil)
    picks.toggle("bug", held: "bug")
    #expect(picks.write(held: ["bug", "ui"]) == ["ui", "docs"])
    picks.toggle("docs", held: nil)
    picks.toggle("bug", held: "bug")
    #expect(picks.write(held: ["bug", "ui"]) == nil)
  }

  @Test func assigneesAreKeptByLoginAndAddedByTheTrackersId() {
    var picks = Picks()
    picks.toggle("u1", held: "Julius")
    picks.toggle("u3", held: nil)
    #expect(picks.write(held: ["Julius", "theo"]) == ["theo", "u3"])
  }

  @Test func loadedPeopleAreFoundWithoutTheirAccents() {
    let people = [Person(login: "jmo", name: "José Müller", id: "u1"), Person(login: "theo", id: "u2")]
    #expect(Candidates.people(people, searched: [], matching: "jose mul").map(\.id) == ["u1"])
    let searched = [Person(login: "mail-only", id: "u9")]
    #expect(Candidates.people(people, searched: searched, matching: "a@b").map(\.id) == ["u9"])
  }

  @Test func labelsMatchByNameAndDescription() {
    let labels = [IssueLabel(name: "Priorité"), IssueLabel(name: "ux", description: "Expérience utilisateur"), IssueLabel(name: "bug")]
    func names(_ query: String) -> [String] { Candidates.labels(labels, matching: query).map(\.name) }
    #expect(names("priorite") == ["Priorité"])
    #expect(names("experience") == ["ux"])
    #expect(names("ux exp") == ["ux"])
    #expect(names("  ") == ["Priorité", "ux", "bug"])
  }

  @Test func greekLabelsStayVisibleWhenThePrefixEndsInSigma() {
    let labels = [IssueLabel(name: "Κόσμος"), IssueLabel(name: "ux")]
    #expect(Candidates.labels(labels, matching: "ΚΌΣ").map(\.name) == ["Κόσμος"])
    #expect(Candidates.labels(labels, matching: "κόσμοσ").map(\.name) == ["Κόσμος"])
  }
}

@Suite struct OlderCommentTests {
  private func comment(_ id: String) -> JSON { ["id": JSON(id)] }
  private func ids(_ comments: [JSON]) -> [String] { comments.map { $0.text("id") } }

  @Test func olderPagesGoInFrontAndAReadOfTheIssueDropsThem() {
    let detail: JSON = ["comments": [comment("newest")], "commentsCursor": "first-page"]
    var older = OlderComments()
    #expect(older.cursor(for: detail) == "first-page")
    older.add(["comments": [comment("older"), comment("newest")], "nextCursor": "second"], for: detail, asked: older.reads)
    #expect(ids(older.comments(for: detail)) == ["older", "newest"])
    #expect(older.cursor(for: detail) == "second")
    // Asked for before the issue was read again: dropped.
    let asked = older.reads
    older.refreshed()
    older.add(["comments": [comment("oldest")]], for: detail, asked: asked)
    #expect(ids(older.comments(for: detail)) == ["newest"])
    #expect(older.cursor(for: detail) == "first-page")
  }

  @Test func theLastPageEndsTheWalk() {
    let detail: JSON = ["comments": [], "commentsCursor": "c"]
    var older = OlderComments()
    older.add(["comments": [comment("a")], "nextCursor": .null], for: detail, asked: older.reads)
    #expect(older.cursor(for: detail) == nil)
  }
}

@Suite struct LinkTests {
  let projects = [
    ProjectName(server: "env", id: "p1", title: "api", path: "/a", repository: "github.com/acme/api"),
    ProjectName(server: "env", id: "p2", title: "web", path: "/w", repository: "github.com/acme/web"),
  ]

  private func resolve(_ url: String, trackers: JSON? = nil) -> IssueRef? {
    IssueLinks.resolve(URL(string: url)!, projects: projects, trackers: trackers)
  }

  @Test func theProjectBoundToTheRepositoryReadsItElseOneOnTheHostLends() {
    #expect(resolve("https://github.com/acme/web/issues/7") == IssueRef(
      server: "env", project: "p2", tracker: "github", host: "github.com", scope: "acme/web", key: "7"))
    #expect(resolve("https://github.com/other/repo/issues/9") == IssueRef(
      server: "env", project: "p1", tracker: "github", host: "github.com", scope: "other/repo", key: "9"))
  }

  @Test func otherLinksStayOrdinary() {
    #expect(resolve("https://github.com.evil.example/acme/web/issues/7") == nil)
    #expect(resolve("https://github.com/acme/web/pull/7") == nil)
    #expect(resolve("https://linear.app/acme/issue/WEB-17") == nil)
  }

  @Test func linearLinksNeedAnAccountOnTheirWorkspace() {
    let account: JSON = ["tracker": "linear", "account": "julius", "workspace": "acme"]
    let p1: JSON = ["tracker": "linear", "scope": "API"]
    let p2: JSON = ["tracker": "linear", "scope": "WEB", "additionalScopes": ["DOCS"]]
    let trackers: JSON = ["trackers": [account], "bindings": ["p1": p1, "p2": p2]]
    #expect(resolve("https://linear.app/acme/issue/WEB-17/fix-it", trackers: trackers) == IssueRef(
      server: "env", project: "p2", tracker: "linear", host: "linear.app", scope: "WEB", key: "WEB-17"))
    #expect(resolve("https://linear.app/acme/issue/DOCS-4", trackers: trackers)?.project == "p2")
    let lent = resolve("https://linear.app/acme/issue/OPS-3", trackers: trackers)
    #expect(lent?.project == "p1" && lent?.scope == "OPS" && lent?.key == "OPS-3")
    #expect(resolve("https://linear.app.evil.example/acme/issue/WEB-17", trackers: trackers) == nil)
    // Team keys repeat across workspaces; only the connected one's links are its issues.
    #expect(resolve("https://linear.app/othercorp/issue/WEB-17", trackers: trackers) == nil)

    let second = account.adding(["accountId": "second", "workspace": "othercorp"])
    let both: JSON = [
      "trackers": [account], "accounts": [second], "bindings": ["p1": p1],
      "accountBindings": ["p2": p2.adding(["accountId": "second"])],
    ]
    #expect(resolve("https://linear.app/othercorp/issue/WEB-17", trackers: both)?.project == "p2")
    #expect(resolve("https://linear.app/acme/issue/WEB-17", trackers: both)?.project == "p1")
  }
}

@Suite struct DraftTests {
  @Test func aFailedCommentIsKeptAndASentOneCleared() {
    let drafts = Drafts(stored: nil)
    let key = Drafts.key("s", "https://github.com/acme/api/issues/1")
    #expect(drafts.beginPost(key) == nil)
    drafts[comment: key].body = "Hello"
    #expect(drafts.beginPost(key)?.body == "Hello")
    // Locked while on its way.
    #expect(drafts.beginPost(key) == nil)
    drafts.finishPost(key, sent: false)
    #expect(drafts[comment: key] == Drafts.Comment(body: "Hello"))
    _ = drafts.beginPost(key)
    drafts.finishPost(key, sent: true)
    #expect(drafts[comment: key] == Drafts.Comment())
  }

  @Test func draftsOutliveARestartAndNothingStaysOnItsWay() {
    let stored = UserDefaults(suiteName: "o2.issues.tests.\(UUID().uuidString)")!
    let drafts = Drafts(stored: stored)
    drafts[comment: "a"].body = "Half written"
    drafts[edit: "a"].title = "New title"
    drafts.new.title = "A new issue"
    _ = drafts.beginPost("a")
    let again = Drafts(stored: stored)
    #expect(again[comment: "a"] == Drafts.Comment(body: "Half written"))
    #expect(again[edit: "a"].title == "New title")
    #expect(again.new.title == "A new issue")
    stored.removeObject(forKey: "issues.drafts")
  }

  @Test func theHandoffAddsTheIssueOnce() {
    let url = "https://github.com/acme/api/issues/1"
    #expect(Handoff.prompt(url, after: "") == "Work on this issue: \(url)")
    #expect(Handoff.prompt(url, after: "Also:") == "Also:\n\nWork on this issue: \(url)")
    #expect(Handoff.prompt(url, after: "See \(url)") == "See \(url)")
  }
}
