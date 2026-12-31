import Foundation
import T3Kit
import Testing
@testable import PullRequests

private func comment(_ id: String, _ at: Int, kind: String = "issue-comment", state: String? = nil, bot: Bool = false,
                     login: String = "ada", body: String = "Text") -> JSON {
  [
    "id": JSON(id), "kind": JSON(kind), "createdAt": JSON("2026-01-01T00:00:\(10 + at)Z"), "body": JSON(body),
    "author": ["login": JSON(login), "isBot": .bool(bot)], "reviewState": JSON(state),
  ]
}

private func commit(_ oid: String, _ at: Int) -> JSON {
  ["oid": JSON(oid), "committedDate": JSON("2026-01-01T00:00:\(10 + at)Z")]
}

@Suite struct ActivityTests {
  @Test func threadsSitWhereTheyStartedAndClaimTheirComments() {
    let activity: JSON = [
      "comments": .array([comment("a", 1), comment("root", 2, kind: "review-comment"), comment("b", 3)]),
      "reviewThreads": .array([["id": "t", "comments": .array([comment("root", 2)])]]),
    ]
    let items = Activity.conversation(activity)
    #expect(items.map(\.id) == ["a", "thread:t", "b"])
    // The flat copy of a comment carries more than the one in its thread.
    #expect(Activity.comments(of: items[1])[0].text("kind") == "review-comment")
  }

  @Test func timelineTellsAMergeButNotItsClose() {
    let detail: JSON = ["createdAt": "2026-01-01T00:00:10Z", "mergedAt": "2026-01-01T00:00:19Z", "closedAt": "2026-01-01T00:00:19Z"]
    let items = Activity.timeline(detail: detail, activity: ["commits": .array([commit("abc", 1)]), "comments": .array([comment("a", 2)])])
    #expect(items.map(\.kind) == [.opened, .commit, .comment, .merged])
    let closed = Activity.timeline(detail: ["closedAt": "2026-01-01T00:00:19Z"], activity: [:])
    #expect(closed.map(\.kind) == [.closed])
  }

  @Test func plainCommentsInARowFoldTogether() {
    let activity: JSON = ["comments": .array([comment("a", 1), comment("b", 2), comment("c", 3, kind: "review", state: "APPROVED"), comment("d", 4)])]
    #expect(Activity.rows(Activity.conversation(activity)).map { $0.map(\.id) } == [["a", "b"], ["c"], ["d"]])
  }

  @Test func filterHidesBotsSettledThreadsAndDismissals() {
    let activity: JSON = [
      "comments": .array([
        comment("bot", 1, bot: true), comment("approval", 2, kind: "review", state: "APPROVED", bot: true),
        comment("dismissed", 3, kind: "review", state: "DISMISSED"),
      ]),
      "reviewThreads": .array([
        ["id": "done", "isResolved": true, "comments": .array([comment("x", 4)])],
        ["id": "answered", "comments": .array([comment("y", 5, bot: true), comment("z", 6)])],
      ]),
    ]
    let all = Activity.conversation(activity)
    #expect(Activity.shown(all, bots: false, resolved: false, provider: "github").map(\.id) == ["approval", "thread:answered"])
    #expect(Activity.shown(all, bots: true, resolved: true, provider: "github").count == 5)
    #expect(Activity.shown(all, bots: false, resolved: false, provider: "gitlab").map(\.id).contains("dismissed"))
  }

  @Test func hiddenNotesAreNotABody() {
    #expect(!Activity.hasBody(comment("a", 1, body: "<!-- state\n-->\n")))
    #expect(Activity.hasBody(comment("a", 1, body: "<!-- x --> Done")))
  }

  @Test func reviewersKeepTheirLatestVerdict() {
    let activity: JSON = [
      "comments": .array([
        comment("1", 1, kind: "review", state: "CHANGES_REQUESTED"), comment("2", 2, kind: "review", state: "COMMENTED"),
        comment("3", 3, kind: "review", state: "APPROVED"), comment("4", 4, kind: "review", state: "COMMENTED", login: "bo"),
      ]),
      "commits": .array([commit("abc", 5)]),
    ]
    let found = Activity.reviewers(activity: activity, requested: [["login": "bo"], ["login": "cy"]])
    #expect(found.map { "\($0.login) \($0.state) \($0.outdated)" } == ["ada APPROVED true", "bo COMMENTED false", "cy  false"])
  }

  @Test func checksAreSummedUpAsT3Words() {
    func checks(_ states: String...) -> String { Activity.describe(checks: states.map { ["status": JSON($0)] }) }
    #expect(checks() == "No checks reported")
    #expect(checks("success", "success") == "All checks passed")
    #expect(checks("success", "skipped") == "1 of 2 passing")
    #expect(checks("failure", "success") == "1 of 2 failing")
    #expect(checks("pending", "failure", "action-required") == "1 of 3 running · 1 of 3 awaiting action · 1 failed")
    #expect(Activity.status(check: ["status": "action-required", "url": "https://github.com/o/r/actions/runs/7"]) == "Awaiting approval")
  }
}
