import T3Kit
import Testing
@testable import PullRequests

private let detail: JSON = [
  "state": "open", "isDraft": false, "mergeability": "mergeable", "checks": [["status": "success"]],
  "capabilities": ["actions": ["merge", "ready", "close"], "mergeMethods": ["merge", "squash"]],
  "viewerPermissions": ["actions": ["merge", "ready", "close"]],
  "mergeCapabilities": ["merge": true, "squash": true, "rebase": false],
]

@Suite struct MergeTests {
  @Test func theMethodIsPickedThenTheProjectsThenTheLast() {
    let allowed = ["merge", "squash"]
    #expect(Merge.method(allowed, current: "squash", project: "merge", last: "merge") == "squash")
    #expect(Merge.method(allowed, project: "squash", last: "merge") == "squash")
    #expect(Merge.method(allowed, project: "rebase", last: "squash") == "squash")
    #expect(Merge.method(["rebase"], project: nil, last: "merge") == "rebase")
    let settings: JSON = ["pullRequestMergeMethod": "squash", "projectSettingsOverrides": [
      "own": ["pullRequestMergeMethod": "rebase"], "none": ["pullRequestMergeMethod": .null], "other": [:],
    ]]
    #expect(Merge.projectDefault(settings, project: "own") == "rebase")
    #expect(Merge.projectDefault(settings, project: "none") == nil)
    #expect(Merge.projectDefault(settings, project: "other") == "squash")
  }

  @Test func aRowOffersWhatItsHostReports() {
    // T3: "offers what each host reports, and the host's own set when a server reports none".
    let reported = Merge.hostActions([["host": "Bitbucket.org", "actions": ["merge", "close"]], ["host": "github.com"], ["host": "gitlab.com"]])
    func offered(_ host: String, _ provider: String, _ state: String, draft: Bool = false) -> [String] {
      Merge.quickActions(["state": JSON(state), "isDraft": .bool(draft), "provider": JSON(provider)], host: host, reported: reported)
    }
    #expect(offered("bitbucket.org", "bitbucket", "closed") == [])
    #expect(offered("github.com", "github", "open", draft: true) == ["close", "ready"])
    #expect(offered("github.com", "github", "closed") == ["reopen"])
    #expect(offered("github.com", "github", "merged") == [])
    #expect(offered("gitlab.com", "gitlab", "open") == [])
  }

  @Test func aReadPullRequestCanStillRefuse() {
    func refusal(_ changes: [String: JSON], stack: JSON = .null) -> String? { Merge.refusal(detail.adding(changes), stack: stack) }
    #expect(refusal([:]) == nil)
    #expect(refusal(["state": "merged"]) != nil && refusal(["isDraft": true]) != nil)
    #expect(refusal(["mergeability": "conflicting"])?.contains("conflicts") == true)
    #expect(refusal(["viewerPermissions": ["actions": []]]) == "This pull request cannot be merged.")
    #expect(refusal(["mergeCapabilities": [:]]) == "No merge method is available for this repository.")
    #expect(refusal(["unresolvedThreadsBlockMerge": true]) == Permissions.threadsBlockMerge)
    let stacking: JSON = ["actions": ["merge"], "mergeMethods": ["merge"], "stackActions": true]
    #expect(refusal(["capabilities": stacking], stack: ["number": 1])?.contains("stack") == true)
    #expect(refusal(["capabilities": stacking]) == nil)
    #expect(Merge.question(number: 7, method: "squash") == "This merges #7 using squash.")
    #expect(Merge.question(number: 7, method: "merge") == "This merges #7 using merge.")
  }

  @Test func aLinkedRowRanksConflictsThenDraftThenFailingChecks() {
    // T3's "the compact row's single action slot".
    func action(_ changes: [String: JSON]) -> RowAction? { Permissions(detail: detail.adding(changes)).rowAction }
    #expect(action(["mergeability": "conflicting", "isDraft": true, "checks": [["status": "failure"]]]) == .resolve)
    #expect(action(["isDraft": true, "checks": [["status": "failure"]]]) == .ready)
    #expect(action(["checks": [["status": "failure"], ["status": "pending"]]]) == .fix)
    #expect(action(["checks": [["status": "pending"]]]) == nil)
    #expect(action([:]) == .merge && action(["state": "closed"]) == nil)
  }
}
