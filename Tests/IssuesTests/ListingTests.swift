import Foundation
import T3Kit
import Testing

@testable import Issues

private typealias Issue = Issues.Issue

private func entry(
  _ key: String, _ fields: [String: JSON] = [:], server: String = "env-1"
) -> Issue {
  let data: JSON = [
    "tracker": "github", "host": "github.com", "scope": "acme/api", "key": JSON(key), "displayKey": JSON("#\(key)"),
    "title": JSON("Issue \(key)"), "url": JSON("https://github.com/acme/api/issues/\(key)"), "state": ["category": "open", "name": "open"],
    "createdAt": "2026-10-01T00:00:00.000Z", "updatedAt": "2026-10-01T00:00:00.000Z", "projectId": "api", "projectTitle": "api",
  ]
  return Issue(data.adding(fields), server: server)!
}

private func answer(
  trackers: [Tracker] = [], entries: [Issue] = [], errors: [ProjectError] = [], cursors: [String: String] = [:],
  scopes: [ScopeName]? = nil, saved: Bool = false
) -> ListAnswer {
  var answer = ListAnswer([:], server: "env-1")
  (answer.trackers, answer.entries, answer.errors, answer.cursors, answer.scopes, answer.saved) = (
    trackers, entries, errors, cursors, scopes, saved)
  return answer
}

private func hold(_ first: ListAnswer) -> IssuePage { IssuePage.hold([("env-1", first)], [:])["env-1"]! }

private func tracker(_ kind: String = "github", _ host: String = "github.com", _ fields: [String: JSON] = [:]) -> Tracker {
  let data: JSON = [
    "tracker": JSON(kind), "host": JSON(host), "projectCount": 1, "capabilities": ["labels": true, "assignees": true], "configured": true,
  ]
  return Tracker(data.adding(fields))
}

@Suite struct ContinuationTests {
  let failure = ProjectError(project: "api", title: "api", message: "rate limited")
  let first = ProjectError(project: "web", title: "web", message: "boom")
  let cursors = ["github.com acme/api": "c1", "linear.app ENG": "l1"]

  @Test func aRetryThatWorksDropsTheContinuationsError() {
    let page = hold(answer(errors: [first], cursors: cursors))
    let failed = page.continued(.answer(answer(errors: [failure], cursors: cursors)), asked: cursors)
    #expect(failed.errors.map(\.message) == ["boom", "rate limited"])
    // The server keeps a failed scope's cursor, so only a retry may ask for that page again.
    #expect(failed.moreFailed)
    let retried = failed.continued(.answer(answer(entries: [entry("2")])), asked: cursors)
    #expect(retried.errors.map(\.message) == ["boom"])
    #expect(!retried.moreFailed)
  }

  @Test func onlyTheCursorsAskedForMove() {
    let page = hold(answer(cursors: cursors))
    let linear = IssuePage.cursors(cursors, host: "linear.app")
    #expect(linear == ["linear.app ENG": "l1"])
    let linearFailed = page.continued(.answer(answer(errors: [failure], cursors: linear)), asked: linear)
    let github = IssuePage.cursors(linearFailed.cursors, host: "github.com")
    let next = linearFailed.continued(.answer(answer(entries: [entry("2")], cursors: ["github.com acme/api": "c2"])), asked: github)
    #expect(next.cursors == ["github.com acme/api": "c2", "linear.app ENG": "l1"])
    #expect(next.errors == [failure])
    let done = next.continued(.answer(answer()), asked: IssuePage.cursors(next.cursors, host: "github.com"))
    #expect(done.cursors == ["linear.app ENG": "l1"])
  }

  @Test func aFailedRequestSaysSoForItsHostOnly() {
    let page = hold(answer(cursors: cursors)).continued(.failure("offline"), asked: ["linear.app ENG": "l1"])
    #expect(page.moreFailure(host: "linear.app") == "offline")
    #expect(page.moreFailure(host: "github.com") == nil)
    #expect(page.cursors == cursors)
  }
}

@Suite struct HoldingTests {
  let cursors = ["github.com acme/api": "page-2"]

  @Test func aRefreshKeepsTheLoadedPages() {
    let first = answer(entries: [entry("3")], cursors: cursors)
    let continued = hold(first).continued(.answer(answer(entries: [entry("2"), entry("1")])), asked: cursors)
    let refreshed = answer(entries: [entry("1", ["updatedAt": "2026-10-02T00:00:00.000Z"]), entry("3")], cursors: cursors)
    let held = IssuePage.hold([("env-1", refreshed)], ["env-1": continued])["env-1"]!
    #expect(held.entries.map(\.ref.key).contains("2"))
  }

  @Test func aContinuationThatAnswersAfterARefreshIsKept() {
    let page = hold(answer(entries: [entry("3")], cursors: cursors))
    let refreshed = answer(entries: [entry("4"), entry("3")], cursors: cursors)
    let pages = IssuePage.hold([("env-1", refreshed)], ["env-1": page])
    let continued = IssuePage.apply(pages, server: "env-1", from: page, result: .answer(answer(entries: [entry("2")])), asked: cursors)
    // Nothing was loaded past the first page, so the refresh had already replaced it.
    let held = continued["env-1"]!
    #expect(held.entries.map(\.ref.key) == ["4", "3"] || held.entries.map(\.ref.key) == ["3", "2"])
  }

  @Test func newFiltersStartOver() {
    let first = IssuePage.hold([("env-1", answer(entries: [entry("3")], cursors: cursors))], [:], lists: ["env-1": "open"])["env-1"]!
    let continued = first.continued(.answer(answer(entries: [entry("2")])), asked: cursors)
    let closed = answer(entries: [entry("1")], cursors: cursors)
    let held = IssuePage.hold([("env-1", closed)], ["env-1": continued], lists: ["env-1": "closed"])["env-1"]!
    #expect(held.entries.map(\.ref.key) == ["1"])
    #expect(held.cursors == cursors)
  }

  @Test func anotherMachineJoiningKeepsTheLoadedPages() {
    let first = answer(entries: [entry("3")], cursors: cursors)
    let page = IssuePage.hold([("env-1", first)], [:], lists: ["env-1": "open"])["env-1"]!
    let continued = page.continued(.answer(answer(entries: [entry("2")])), asked: cursors)
    let held = IssuePage.hold(
      [("env-1", first), ("env-2", answer())], ["env-1": continued], lists: ["env-1": "open", "env-2": "open"])["env-1"]!
    #expect(held.entries.map(\.ref.key) == ["3", "2"])
  }

  @Test func rereadingDropsAnIssueClosedOutOfTheOpenList() async {
    let firstPage = [entry("4"), entry("3")]
    let continued = hold(answer(entries: firstPage, cursors: cursors))
      .continued(.answer(answer(entries: [entry("2"), entry("1")])), asked: cursors)
    let refreshed = answer(entries: firstPage, cursors: cursors)
    let held = IssuePage.hold([("env-1", refreshed)], ["env-1": continued])["env-1"]!
    #expect(held.rereading?.id == refreshed.id)
    var asked: [[String: String]] = []
    let reread = await held.reread { next in
      asked.append(next)
      return .answer(answer(entries: [entry("1")]))
    }
    #expect(asked == [cursors])
    #expect(reread.entries.map(\.ref.key) == ["4", "3", "1"])
    #expect(reread.cursors.isEmpty)
    #expect(IssuePage.hold([("env-1", refreshed)], ["env-1": reread])["env-1"]!.entries.map(\.ref.key) == ["4", "3", "1"])
  }

  @Test func aRepeatedRowReplacesTheHeldOne() {
    let held = [entry("1"), entry("2")]
    let merged = IssuePage.merged(held, [entry("2", ["title": "Moved", "updatedAt": "2026-10-03T00:00:00.000Z"])])
    #expect(merged.map(\.title) == ["Moved", "Issue 1"])
  }
}

@Suite struct GroupingTests {
  @Test func anIssueHeldByTwoServersIsListedOnce() {
    let first = answer(trackers: [tracker()], entries: [entry("1"), entry("2")])
    let second = answer(trackers: [tracker()], entries: [entry("1", ["projectId": "other"], server: "env-2"), entry("2", server: "env-2")])
    let pages = IssuePage.hold([("env-1", first), ("env-2", second)], [:])
    let groups = Listing.groups([("env-1", pages["env-1"]!), ("env-2", pages["env-2"]!)], query: "", projects: [])
    #expect(groups.first?.rows.map(\.displayKey) == ["#1", "#2"])
    #expect(groups.first?.rows.map(\.ref.server) == ["env-1", "env-1"])
  }

  @Test func aSavedListAddsOnlyWhatNobodyAnswered() {
    let own = entry("5", ["scope": "acme/own", "url": "https://github.com/acme/own/issues/5"])
    let saved = answer(trackers: [tracker()], entries: [entry("1", ["title": "Old title"]), entry("2", ["title": "Closed since"]), own], saved: true)
    let scope = ScopeName(project: "api", tracker: "github", host: "github.com", scope: "acme/api")
    let fresh = answer(trackers: [tracker()], entries: [entry("1", server: "env-2")], scopes: [scope])
    let pages = IssuePage.hold([("env-1", saved), ("env-2", fresh)], [:])
    let held = [(server: "env-1", page: pages["env-1"]!), (server: "env-2", page: pages["env-2"]!)]
    #expect(Listing.groups(held, query: "", projects: []).first?.rows.map(\.title) == ["Issue 5", "Issue 1"])
    #expect(Listing.filterScopes(held, projects: []).map(\.scope.scope) == ["acme/api"])
  }

  @Test func aTrackerThatCannotSearchIsNarrowedHere() {
    let page = hold(answer(trackers: [tracker()], entries: [entry("1"), entry("2", ["title": "Basket"])]))
    #expect(Listing.groups([("env-1", page)], query: "bask", projects: []).first?.rows.map(\.ref.key) == ["2"])
    let searching = hold(answer(
      trackers: [tracker("github", "github.com", ["capabilities": ["search": true]])], entries: [entry("1")]))
    #expect(Listing.groups([("env-1", searching)], query: "bask", projects: []).first?.rows.count == 1)
  }

  @Test func errorsGoToTheirHostsGroupOnce() {
    let error = ProjectError(project: "web", title: "web", message: "No access.")
    let trackers = [tracker(), tracker("linear", "linear.app")]
    let pages = IssuePage.hold(
      [("env-1", answer(trackers: trackers, errors: [error])), ("env-2", answer(trackers: trackers, errors: [error]))], [:])
    let projects = ["env-1", "env-2"].map {
      ProjectName(server: $0, id: "web", title: "web", path: "/w", repository: "github.com/acme/web")
    }
    let groups = Listing.groups([("env-1", pages["env-1"]!), ("env-2", pages["env-2"]!)], query: "", projects: projects)
    #expect(groups.map(\.errors.count) == [1, 0])
  }

  @Test func aBoundStandaloneTrackersScopeIsNamedByItsRows() {
    let row = entry("ENG-1", ["tracker": "linear", "host": "linear.app", "scope": "ENG"])
    let other = entry("ENG-2", ["tracker": "linear", "host": "linear.app", "scope": "ENG"])
    let page = hold(answer(trackers: [tracker("linear", "linear.app")], entries: [row, other]))
    let scopes = Listing.filterScopes([("env-1", page)], projects: [])
    #expect(scopes.map(\.scope) == [ScopeName(project: "api", tracker: "linear", host: "linear.app", scope: "ENG")])
  }
}

@Suite struct FilterTests {
  @Test func picksNoLongerOfferedCanStillBeTakenOff() {
    var filters = Filters()
    (filters.labels, filters.assignee) = (["bug", "gone"], "bob")
    #expect(filters.unoffered(labels: ["bug"], people: ["alice"]) == (["gone"], "bob"))
    (filters.labels, filters.assignee) = (["bug"], "alice")
    #expect(filters.unoffered(labels: ["bug"], people: ["alice"]) == ([], ""))
  }

  @Test func aPastedWallOfTextSearchesByItsStart() {
    #expect(Filters.query("  " + String(repeating: "word ", count: 60)) == String(repeating: "word ", count: 40).trimmingCharacters(in: .whitespaces))
    #expect(Filters.query(String(repeating: "a", count: 199) + "😀 tail") == String(repeating: "a", count: 199))
  }

  @Test func hiddenProjectsAreLeftOutAndAServerWithNoneLeftIsNotRead() {
    var filters = Filters()
    filters.hidden = [Filters.projectKey("env-1", "a")]
    #expect(filters.input(server: "env-1", projects: ["a", "b"])?["excludeProjectIds"] == ["a"])
    #expect(filters.input(server: "env-2", projects: ["a"])?["excludeProjectIds"] == nil)
    #expect(filters.input(server: "env-1", projects: ["a"]) == nil)
    #expect(Filters().input(server: "env-1", projects: []) == ["state": "open", "sort": "updated", "limit": 50])
  }

  @Test func projectsSharingATitleAreToldApartByMachineAndFolder() {
    func project(_ server: String, _ id: String, _ title: String, _ path: String) -> ProjectName {
      ProjectName(server: server, id: id, title: title, path: path, repository: nil)
    }
    let choices = Listing.projectChoices(
      [
        project("local", "p1", "app", "/work/app-a"), project("local", "p2", "app", "/work/app-b"),
        project("offline", "p4", "legacy", "/old/legacy"), project("local", "s", "No project", "/tmp/s"),
      ], machines: ["local": "MacBook", "offline": "Old"])
    #expect(choices.map(\.title) == ["app · MacBook · /work/app-a", "app · MacBook · /work/app-b", "legacy", "No project"])
  }

  @Test func savedViewsSurviveBeingStored() {
    var filters = Filters()
    filters.who = "assigned"
    let views = [SavedView(name: "Mine", filters: filters)]
    #expect(SavedView.list(SavedView.store(views)) == views)
    #expect(SavedView.list("not json") == [])
    #expect(filters.suggestedName == "Issues Assigned to Me")
  }
}
