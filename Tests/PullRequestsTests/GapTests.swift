import Foundation
import Testing
import T3Kit

@testable import PullRequests

// The #require macro can't take the module-qualified name.
private typealias Row = PullRequests.Entry

@Suite struct RowStatusTests {
  func status(_ fields: [String: JSON]) -> String? {
    var row: [String: JSON] = ["state": "open", "baseBranch": "main"]
    row.merge(fields) { $1 }
    return RowStatus(.object(row))?.text
  }

  /// The order of pullRequestRowStatus.
  @Test func theFirstThingItWaitsOnIsSaid() {
    #expect(status(["state": "merged", "checksState": "failing"]) == nil)
    #expect(status(["checksState": "failing", "mergeability": "conflicting"]) == "Checks failing")
    #expect(status(["mergeability": "conflicting", "isDraft": true]) == "Conflicts with main")
    #expect(status(["reviewDecision": "changes-requested", "isDraft": true]) == "Changes requested")
    #expect(status(["isDraft": true, "viewerReviewRequested": true]) == "Draft")
    #expect(status(["viewerReviewRequested": true, "checksState": "pending"]) == "Your review")
    #expect(status(["checksState": "pending", "reviewDecision": "review-required"]) == "Checks running")
    #expect(status(["reviewDecision": "review-required", "checksState": "passing"]) == "Review required")
    #expect(status(["reviewDecision": "approved", "checksState": "passing"]) == "Ready to merge")
    #expect(status(["reviewDecision": "approved"]) == "Approved")
    #expect(status(["checksState": "passing"]) == "Checks passing")
    #expect(status([:]) == nil)
  }

  @Test func aHostMatchTheRowDoesNotShowIsSaidToBeInTheDescription() throws {
    let row = try #require(Row(
      ["projectId": "p", "host": "host.invalid", "repository": "o/r", "number": 4, "title": "Sync notes"], server: "a", viewers: nil, role: "all"))
    #expect(!row.matchedElsewhere("sync"))
    #expect(!row.matchedElsewhere("4"))
    #expect(row.matchedElsewhere("offline"))
    #expect(!row.matchedElsewhere(""))
  }
}

@Suite struct ListChoiceTests {
  @Test func filtersAndOrderSurvive() {
    var choices = ListChoices()
    choices.filters.state = "merged"
    choices.sort = .newest
    #expect(ListChoices.read(choices.data) == choices)
    #expect(ListChoices.read(nil) == ListChoices())
    #expect(ListChoices.read(Data("nonsense".utf8)) == ListChoices())
  }

  @Test func viewNames() {
    let views = [SavedView(name: "Mine", filters: Filters())]
    #expect(SavedView.refusal("  ", in: views) != nil)
    #expect(SavedView.refusal("mine", in: views) != nil)
    #expect(SavedView.refusal("mine", in: views, editing: "Mine") == nil)
    #expect(SavedView.refusal("Other", in: views) == nil)
  }

  @Test func aViewIsChangedByItsFiltersOrOrder() {
    var choices = ListChoices()
    // A view saved before orders were kept is not changed by one.
    #expect(!SavedView(name: "a", filters: choices.filters).differs(choices))
    let view = SavedView(name: "a", filters: choices.filters, sort: .ready)
    choices.sort = .oldest
    #expect(view.differs(choices))
  }

  @Test func refreshesNoSoonerThanTenSeconds() {
    let now = Date.now
    #expect(!LiveRefresh.due(now, last: now.addingTimeInterval(-9)))
    #expect(LiveRefresh.due(now, last: now.addingTimeInterval(-10)))
  }

  @Test func aPastedAddressOpens() {
    let projects = [(id: "p", server: "a", repository: Optional("host.invalid/org/repo"))]
    #expect(Request.pasted(" https://host.invalid/org/repo/pull/7 ", among: projects)?.number == 7)
    // Another repository of a host a project can read.
    #expect(Request.pasted("https://host.invalid/org/other/pull/8", among: projects)?.project == "p")
    #expect(Request.pasted("https://elsewhere.invalid/org/repo/pull/8", among: projects) == nil)
    #expect(Request.pasted("see https://host.invalid/org/repo/pull/7", among: projects) == nil)
    #expect(Request.pasted("label:bug", among: projects) == nil)
  }
}

@Suite struct DetailRuleTests {
  let detail: JSON = ["state": "open", "viewer": "Me", "author": ["login": "them"]]

  /// resolvePullRequestViewerReview.
  @Test func oneClickApprove() {
    #expect(ViewerReview.of(detail, canApprove: true, verdicts: []) == .approve)
    #expect(ViewerReview.of(detail, canApprove: true, verdicts: [("me", "APPROVED", false)]) == .approved)
    #expect(ViewerReview.of(detail, canApprove: true, verdicts: [("me", "APPROVED", true)]) == .approve)
    #expect(ViewerReview.of(detail, canApprove: false, verdicts: []) == nil)
    #expect(ViewerReview.of(detail.laid(under: ["isDraft": true]), canApprove: true, verdicts: []) == nil)
    #expect(ViewerReview.of(detail.laid(under: ["state": "merged"]), canApprove: true, verdicts: []) == nil)
    #expect(ViewerReview.of(detail.laid(under: ["author": ["login": "me"]]), canApprove: true, verdicts: []) == nil)
  }

  @Test func checkoutCommands() {
    #expect(CheckoutCommand.of(["provider": "github"], number: 4) == "gh pr checkout 4")
    #expect(CheckoutCommand.of(["provider": "gitlab"], number: 4) == "glab mr checkout 4")
    #expect(CheckoutCommand.of(["provider": "forgejo", "url": "https://host.invalid/o/r/pulls/4"], number: 4)
      == "git fetch 'https://host.invalid/o/r' refs/pull/4/head && git checkout -B pulls/4 FETCH_HEAD")
    #expect(CheckoutCommand.of(["provider": "bitbucket", "headBranch": "a; rm", "headRepositoryNameWithOwner": "o/r"], number: 4) == nil)
    #expect(CheckoutCommand.of(["provider": "future"], number: 4) == nil)
  }

  @Test func runsAbout() {
    let rows = RunsAbout.rows(["runs": [["runId": "r", "workflow": "release", "title": "Ship", "status": "waiting", "detail": "sleep x"],
                                        ["runId": "s", "workflow": "review", "status": "completed"]],
                               "questions": [["runId": "r", "name": "go", "request": ["title": "Ship it?"]]]], environment: "e")
    #expect(rows.map(\.state) == ["Needs you", "Done"])
    #expect(rows[0].question == "Ship it?")
    #expect(RunsAbout.word("waiting", detail: "agent x") == "Working")
    #expect(RunsAbout.word("paused", detail: "") == "Paused")
  }
}

@Suite struct DiffRuleTests {
  /// The cases of changedFileKind.test.ts.
  @Test(arguments: [
    ("App.xcworkspace/xcshareddata/swiftpm/Package.resolved", "generated"), ("go.work.sum", "generated"), ("MODULE.bazel.lock", "generated"),
    ("pixi.lock", "generated"), ("gen/user_pb.d.ts", "generated"), ("lib/google/cloud/speech/v1/cloud_speech_pb.rb", "generated"),
    ("proto/user_pb2_grpc.pyi", "generated"), ("lib/models/user.freezed.dart", "generated"), ("Sources/Proto/user.pb.swift", "generated"),
    ("Sources/Proto/user.grpc.swift", "generated"), ("lib/src/user.pbgrpc.dart", "generated"), ("api/user.pb.gw.go", "generated"),
    ("api/v1/zz_generated.deepcopy.go", "generated"), ("Forms/MainForm.Designer.cs", "generated"), ("Models/User.g.cs", "generated"),
    ("obj/MainWindow.g.i.cs", "generated"), ("Program.cs", "code"), ("Sources/App/GrpcClient.swift", "code"), ("src/types.pyi", "code"),
    ("src/contest.py", "code"), ("polls/Tests.py", "tests"), ("polls/contests.py", "code"), ("codex-rs/core/src/session/tests.rs", "tests"),
    ("src/host/ut_host/SearchTests.cpp", "tests"), ("Source/WebCore/svg/SVGTests.cpp", "code"), ("lldb/source/Utility/FileSpec.cpp", "code"),
    ("clang/unittests/Format/FormatTestComments.cpp", "tests"), ("unittests/README.md", "docs"), ("docs/python_unittest.md", "docs"),
    ("test/fixtures/pr.json", "mocks"), ("src/MockTransport.ts", "mocks"), ("pnpm-lock.yaml", "generated"), ("convex/_generated/api.d.ts", "generated"),
    ("src/agent.eval.ts", "tests"), ("packages/parser/test.js", "tests"), ("src/Spec.TSX", "tests"), ("scripts/test.json", "code"),
    ("src/latest.ts", "code"), ("__mocks__/Button.stories.tsx", "mocks"), ("README.md", "docs"), ("README", "docs"),
    ("packages/example/CHANGELOG", "docs"), ("LICENCE", "docs"), ("crates/bevy_ecs/LICENSE-APACHE", "docs"), ("bin/license-check", "code"),
    ("__fixtures__/README", "mocks"), ("src/License.ts", "code"), ("bin/readme-tool", "code"),
  ])
  func kinds(path: String, kind: String) {
    #expect(ChangedFile.kind(path).rawValue == kind)
  }

  @Test func whitespaceAloneIsNotAChange() throws {
    let patch = try #require(Patch.parse("""
      diff --git a/f b/f
      --- a/f
      +++ b/f
      @@ -1,3 +1,4 @@
       start
      -a
      -b
      +  a
      +new
      +b\t
       end
      """).first)
    let shown = patch.hidingWhitespace()
    #expect(shown.lines.map(\.text) == ["@@ -1,3 +1,4 @@", " start", "   a", "+new", " b\t", " end"])
    #expect((shown.added, shown.removed) == (1, 0))
    #expect(!shown.whitespaceOnly)
    // The host still counts the line as added, which is where a comment on it goes.
    #expect(shown.draft(2)?["position"] == ["kind": "added", "newLine": 2])
  }

  @Test func aHunkOfWhitespaceAloneGoes() throws {
    let patch = try #require(Patch.parse("""
      diff --git a/f b/f
      @@ -1 +1 @@
      -a
      + a
      """).first)
    let shown = patch.hidingWhitespace()
    #expect(shown.whitespaceOnly)
    #expect(shown.lines.isEmpty)
    #expect((shown.added, shown.removed) == (0, 0))
  }
}

@MainActor struct WatchTests {
  @Test func onlyAnOpenWatchedLinkSaysSo() {
    let watch: JSON = ["startedAt": "2026-09-01T00:00:00.000Z"]
    #expect(LinkedRequests.isWatched(["watch": watch, "snapshot": ["state": "open"]]))
    #expect(LinkedRequests.isWatched(["watch": watch]))
    #expect(!LinkedRequests.isWatched(["watch": watch, "snapshot": ["state": "merged"]]))
    #expect(!LinkedRequests.isWatched(["snapshot": ["state": "open"]]))
  }
}

struct ListWidthTests {
  @Test func theListStaysWideEnoughAndLeavesTheDetailRoom() {
    #expect(ListWidth.shown(0, in: 1200) == 410)
    #expect(ListWidth.shown(2000, in: 1200) == 780)
    #expect(ListWidth.shown(10, in: 1200) == 260)
  }
}
