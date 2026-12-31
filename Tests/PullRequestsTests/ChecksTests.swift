import T3Kit
import Testing
@testable import PullRequests

/// pullRequestChecks.test.ts, and when the card reads again.
@Suite struct ChecksTests {
  private func check(_ name: String, _ status: String) -> JSON { ["name": JSON(name), "status": JSON(status)] }
  private func detail(_ checks: [JSON], _ extra: [String: JSON] = [:]) -> JSON {
    JSON.object(["title": "Cache the title", "state": "open", "checks": .array(checks)]).adding(extra)
  }

  @Test func freshChecksReplaceOnlyWhatTheyKnow() {
    let original = detail([check("build", "pending"), check("test", "pending")])
    let checks: JSON = .array([check("build", "pending"), check("test", "success")])
    let found: JSON = ["state": "closed", "checks": checks]
    #expect(Checks.resolve(original, with: found, newer: true) == original.adding(["state": "closed", "checks": checks]))
    #expect(Checks.resolve(original, with: found, newer: false) == original)
    #expect(Checks.resolve(original, with: .null, newer: true) == original)
    #expect(Checks.resolve(.null, with: found, newer: true) == .null)
    #expect(Checks.resolve(original.adding(["state": "merged"]), with: found, newer: true).text("state") == "merged")
  }

  @Test func newerChecksOutliveAnOlderCachedDetail() {
    let pending = check("build", "pending")
    let cached = detail([pending], ["observedAt": 1000, "workflowApprovalsRequired": 1])
    let passed: JSON = .array([check("build", "success")])
    let checks: JSON = ["state": "open", "checks": passed, "observedAt": 2000, "workflowApprovalsRequired": 0]
    let resolved = Checks.resolve(cached, with: checks, newer: false)
    #expect(resolved["checks"] == passed)
    #expect(resolved["workflowApprovalsRequired"] == 0)
    #expect(resolved["observedAt"] == 1000)
    #expect(Checks.resolve(cached, with: checks.adding(["workflowApprovalsRequired": 2]), newer: false)["workflowApprovalsRequired"] == 2)
    let unsaid: JSON = ["state": "open", "checks": passed]
    #expect(Checks.resolve(cached, with: unsaid, newer: true)["workflowApprovalsRequired"] == 0)
    let waiting: JSON = ["state": "open", "checks": .array([check("build", "action-required")])]
    #expect(Checks.resolve(cached, with: waiting, newer: true)["workflowApprovalsRequired"] == 1)
    let refreshed = detail([pending], ["observedAt": 3000])
    #expect(Checks.resolve(refreshed, with: checks, newer: true) == refreshed)
  }

  @Test func onlyRunningChecksAreAskedAboutAgain() {
    #expect(Checks.running(detail([check("a", "success"), check("b", "pending")])))
    #expect(Checks.running(detail([check("a", "action-required")])))
    #expect(!Checks.running(detail([check("a", "success"), check("b", "failure")])))
    #expect(!Checks.running(detail([])))
    #expect(!Checks.running(detail([check("a", "pending")], ["state": "merged"])))
    #expect(!Checks.running(.null))
    #expect(Checks.wait == .seconds(45))
  }

  @Test func whatNeedsSomeoneComesFirst() {
    let names = ["success", "pending", "failure", "skipped", "action-required", "cancelled", "neutral"]
    let groups = Checks.groups(names.map { check($0, $0) })
    #expect(groups.attention.map { $0.text("name") } == ["failure", "action-required", "cancelled"])
    #expect(groups.running.map { $0.text("name") } == ["pending"])
    #expect(groups.done.map { $0.text("name") } == ["success", "skipped", "neutral"])
  }
}

@Suite struct CommentAndCloseTests {
  private struct Refused: Error {}

  private func run(failing method: String?) async -> (asked: [String], refusal: String?, threw: Bool) {
    var asked = [String]()
    let ref = Request(["projectId": "p", "host": "github.com", "repository": "o/r", "number": 7], server: "a")!
    do {
      let refusal = try await Change.comment("Superseded.", then: "close") { change in
        let request = change.request(ref, head: "abc")
        asked.append(request.method)
        if request.method == method { throw Refused() }
      }
      return (asked, refusal, false)
    } catch { return (asked, nil, true) }
  }

  @Test func theCommentGoesFirst() async {
    let done = await run(failing: nil)
    #expect(done.asked == ["pullRequests.comment", "pullRequests.runAction"])
    #expect(done.refusal == nil && !done.threw)
  }

  @Test func aCommentThatFailsClosesNothing() async {
    let failed = await run(failing: "pullRequests.comment")
    #expect(failed.asked == ["pullRequests.comment"])
    #expect(failed.threw)
  }

  @Test func aRefusedCloseIsReportedAfterTheCommentIsUp() async {
    let refused = await run(failing: "pullRequests.runAction")
    #expect(!refused.threw)
    #expect(refused.refusal?.hasPrefix("Could not close.") == true)
  }

  @Test func closeAndReopenFollowTheState() {
    func followUp(_ state: String, _ actions: JSON) -> String? {
      Permissions(detail: ["state": JSON(state), "capabilities": ["actions": actions], "viewerPermissions": ["actions": actions]]).commentFollowUp
    }
    #expect(followUp("open", ["close", "reopen"]) == "close")
    #expect(followUp("closed", ["close", "reopen"]) == "reopen")
    #expect(followUp("merged", ["close", "reopen"]) == nil)
    #expect(followUp("open", ["merge"]) == nil)
  }

  @Test func onlyKindsWithChangesAreListed() {
    let rows = FileKind.rows(["docs": ["additions": 6, "deletions": 1], "tests": ["additions": 0, "deletions": 0],
                              "code": ["additions": 28, "deletions": 8]])
    #expect(rows == [FileKind(name: "Code", added: 28, removed: 8), FileKind(name: "Docs", added: 6, removed: 1)])
    #expect(FileKind.rows(.null).isEmpty)
  }
}
