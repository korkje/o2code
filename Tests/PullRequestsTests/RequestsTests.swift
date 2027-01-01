import Foundation
import Testing
import T3Kit

@testable import PullRequests

// The #require macro can't take the module-qualified name.
private typealias Row = PullRequests.Entry

@Suite struct RequestsTests {
  let base: JSON = ["host":"host.invalid", "repository":"org/repo", "projectId":"p", "number":42]

  @Test func roundTripAndForwardCompatibility() throws {
    let row = base.adding(["state":"future", "checksState":"waiting", "unknown":true])
    let entry = try #require(Row(row, server:"a", viewers:nil, role:"all"))
    #expect(entry.id.input == base)
    #expect(Request(try JSON.parse(entry.id.panel.value)) == entry.id)
    #expect(entry.id != Request(row, server:"b"))
    #expect(Request(base.adding(["number":0]), server:"a") == nil)
    #expect(Request(base.adding(["number":.number(1.5)]), server:"a") == nil)
    #expect(Request(.null) == nil)
  }

  @Test func links() throws {
    let ref = try #require(Request(base, server:"a"))
    let url = "https://host.invalid/org/repo/pull/42"
    let link = ref.link("t", url:url, commandId:"c")
    #expect(link == ["type":"thread.pull-request.link","threadId":"t","commandId":"c","host":"host.invalid","repository":"org/repo","number":42,"source":"manual","url":JSON(url)])
    #expect(ref.link("t", url:nil, commandId:"c") == ["type":"thread.pull-request.unlink","threadId":"t","commandId":"c","host":"host.invalid","repository":"org/repo","number":42])
    func web(_ value: String) throws -> URL { try #require(URL(string: value)) }
    let parsed = try #require(Request.parse(try web(url + "/files")))
    #expect(parsed["number"] == 42)
    #expect(Request.parse(try web("https://host.invalid/org/team/repo/-/merge_requests/7#note"))?["repository"] == "org/team/repo")
    #expect(Request.parse(try web("https://host.invalid/org/repo/issues/42")) == nil)
    let hidden = link.adding(["source":"stack-dismissed"])
    #expect(LinkedRequests.visible(["pullRequests":[hidden],"branchPullRequest":link]).isEmpty)
    #expect(LinkedRequests.visible(["pullRequests":[link],"linkedPullRequest":link]) == [link])
  }

  @Test func prepareThread() throws {
    let ref = try #require(Request(base, server:"a"))
    #expect(ref.prepare(["workspaceRoot":"/repo","url":"link"]) == ["cwd":"/repo","reference":"link","mode":"worktree"])
    let checkout: JSON = ["branch":"fix","worktreePath":"/tree"]
    #expect(ref.launch(["initialMessage":["text":"no"],"projectId":"p"], checkout:checkout, title:"Fix") ==
      ["projectId":"p","title":"#42 Fix","generateTitle":false,"workspaceStrategy":["type":"existing_worktree","worktreePath":"/tree","branch":"fix"]])
    #expect(ref.launch([:], checkout:checkout.adding(["isOnPullRequestHead":false]), title:"Fix") == nil)
  }

  @Test func exactWrites() throws {
    let ref = try #require(Request(base, server:"a"))
    let draft: JSON = ["path":"code","position":["kind":"added","newLine":2],"body":"line"]
    let examples: [(Change, String, [String: JSON])] = [
      (.comment("body"), "comment", ["body":"body"]),
      (.reply("t","reply"), "replyToThread", ["threadId":"t","body":"reply"]),
      (.resolve("t",true), "setThreadResolution", ["threadId":"t","resolved":true]),
      (.reaction(nil,"heart",true), "setReaction", ["content":"heart","reacted":true]),
      (.reaction("id","laugh",false), "setReaction", ["subjectId":"id","content":"laugh","reacted":false]),
      (.edit("title",""), "update", ["title":"title","body":""]),
      (.reviewer(["kind":"team","id":"team","isRequested":true]), "requestReviewers", ["reviewers":[["kind":"team","id":"team"]],"requested":false]),
      (.label(["name":"bug","isApplied":false]), "setLabels", ["labels":["bug"],"applied":true]),
      (.viewed("file",false), "setFilesViewed", ["files":[["path":"file","viewed":false]]]),
      (.action("merge","squash"), "runAction", ["action":"merge","mergeMethod":"squash","expectedHeadSha":"sha","replyWithSummary":true]),
      (.action("update-branch","rebase"), "runAction", ["action":"update-branch","updateMethod":"rebase","replyWithSummary":true]),
      (.action("enable-auto-merge","merge"), "runAction", ["action":"enable-auto-merge","mergeMethod":"merge","expectedHeadSha":"sha","replyWithSummary":true]),
      (.action("delete-branch"), "runAction", ["action":"delete-branch","replyWithSummary":true]),
      (.maintainerEdits(false), "update", ["maintainerCanModify":false]),
      (.editComment("c","issue-comment","new"), "updateComment", ["commentId":"c","kind":"issue-comment","body":"new"]),
      (.writeGuide, "generateReviewGuide", [:]),
      (.review("comment","",[draft]), "submitReview", ["verdict":"comment","body":"","comments":[draft],"expectedHeadSha":"sha"]),
      (.review("approve","",[]), "submitReview", ["verdict":"approve","body":"","comments":[],"expectedHeadSha":"sha"]),
      (.review("request-changes","fix",[]), "submitReview", ["verdict":"request-changes","body":"fix","comments":[],"expectedHeadSha":"sha"]),
    ]
    for (action, method, fields) in examples {
      let request = action.request(ref, head:"sha")
      #expect(request.method == "pullRequests." + method)
      #expect(request.input == JSON.object((base.object ?? [:]).merging(fields) { $1 }))
    }
    for action in ["close","reopen","ready","draft"] {
      let result = Change.action(action).request(ref, head:nil)
      #expect(result.method == "pullRequests.runAction")
      #expect(result.input == base.adding(["action":JSON(action),"replyWithSummary":true]))
    }
    let rejection: JSON = [["error":["detail":"The branch was updated."]]]
    #expect(explain(ConnectionError.rejected(rejection)) == "The branch was updated.")
  }

  @Test func permissions() {
    let supported: JSON = ["merge","ready","draft","update-branch","reopen","close"]
    let detail: JSON = [
      "state":"open","isDraft":false,"mergeability":"mergeable","baseComparison":"behind",
      "capabilities":["actions":supported,"mergeMethods":["squash","merge","future"],"updateMethods":["merge","rebase"]],
      "viewerPermissions":["actions":supported,"updateMethods":["rebase"]],
      "mergeCapabilities":["squash":true,"merge":false,"rebase":true,"future":true],
    ]
    let rules = Permissions(detail:detail)
    #expect(rules.merges == ["squash"])
    #expect(rules.updates == ["rebase"])
    #expect(rules.can("merge") && rules.can("update-branch") && rules.can("draft") && rules.can("close"))
    #expect(!rules.can("ready") && !rules.can("reopen"))
    #expect(!Permissions(detail:detail.adding(["viewerPermissions":[:]])).can("merge"))
    #expect(!Permissions(detail:detail.adding(["mergeability":"conflicting"])).can("merge"))
    #expect(!Permissions(detail:detail.adding(["baseComparison":"up-to-date"])).can("update-branch"))
    #expect(Permissions(detail:detail.adding(["state":"closed"])).can("reopen"))
    #expect(!Permissions(detail:detail.adding(["state":"merged"])).can("reopen"))
    #expect(!Permissions(detail:detail.adding(["isDraft":true])).can("merge"))
  }

  @Test func query() {
    var filter = Filters()
    filter.search = #"is:pr -is:draft review:required checks:success label:"needs tests",bug -label:wip author:@me sync"#
    #expect(filter.input == [
      "state":"open","involvement":"all","limit":99,"query":"sync",
      "filters":["draft":"hide","review":"review-required","checks":"passing","labels":[["needs tests","bug"]],"excludedLabels":["wip"],"author":"@me"],
    ])
    filter.search = "author:first author:second status:pending type:pr"
    #expect(filter.input["filters"] == nil)
    filter.search = String(repeating:"🦊", count:201)
    #expect(filter.input.text("query").utf16.count == 200)
  }

  @Test func groupingAndRank() throws {
    let sample = base.adding(["state":"open","author":["login":"self"],"viewer":"SELF","viewerReviewRequested":true])
    func entry(_ fields: [String:JSON]) throws -> Row {
      try #require(Row(sample.adding(fields), server:"a", viewers:nil, role:"all"))
    }
    #expect(try entry([:]).group == "Authored")
    #expect(try entry(["viewer":"other"]).group == "Review requested")
    let ready = try entry(["checksState":"passing","reviewDecision":"approved"])
    let draft = try entry(["isDraft":true])
    let closed = try entry(["state":"closed"])
    let conflict = try entry(["mergeability":"conflicting"])
    let rows = [closed,conflict,draft,ready]
    #expect(rows.sorted { $0.before($1, by:.ready) }.map(\.ready) == [0,2,3,4])
    #expect(rows.sorted { $0.before($1, by:.blocked) }.map(\.blocked) == [0,3,5,6])
  }

  @Test func inlinePositions() throws {
    let text = """
    diff --git a/before b/after
    --- a/before
    +++ b/after
    @@ -7,2 +10,2 @@
     kept
    -gone
    +added
    """
    let file = try #require(Patch.parse(text).first)
    #expect(file.draft(0) == nil)
    #expect(file.draft(1)?["position"] == ["kind":"context","oldLine":7,"newLine":10,"side":"right"])
    #expect(file.draft(2)?["position"] == ["kind":"deleted","oldLine":8])
    #expect(file.draft(3) == ["path":"after","oldPath":"before","position":["kind":"added","newLine":11]])
    #expect(file.added == 1 && file.removed == 1)
  }

  @Test func longPatch() throws {
    let raw = "diff --git a/file b/file\n--- /dev/null\n+++ b/file\n@@ -0,0 +1,20000 @@\n" + String(repeating:"+line\n", count:20000)
    let file = try #require(Patch.parse(raw).first)
    #expect(file.lines.count == 20001)
    #expect(file.draft(20000)?["position"]?["newLine"] == 20000)
  }

  @Test func theOpenRequestLinkedLastComesFirst() {
    func link(_ number: Int, _ state: String, linked: Int, changed: Int) -> JSON {
      ["number": .number(Double(number)), "linkedAt": JSON("2026-01-0\(linked)T00:00:00.000Z"), "snapshot": ["state": JSON(state), "updatedAt": JSON("2026-02-0\(changed)T00:00:00.000Z")]]
    }
    func order(_ links: [JSON]) -> [Int] { LinkedRequests.ordered(links).compactMap { $0["number"]?.int } }
    #expect(order([]).isEmpty)
    #expect(order([link(1, "merged", linked: 1, changed: 1), link(2, "merged", linked: 2, changed: 3), link(3, "merged", linked: 3, changed: 2)]) == [2, 3, 1])
    #expect(order([link(1, "merged", linked: 4, changed: 9), link(2, "open", linked: 1, changed: 8), link(3, "open", linked: 2, changed: 1)]) == [3, 1, 2])
  }
}
