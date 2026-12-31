import AppKit
import Foundation
import T3Kit
import Testing
@testable import PullRequests

private let patch = """
diff --git a/a.swift b/a.swift
--- a/a.swift
+++ b/a.swift
@@ -1,4 +1,5 @@
 func total() -> Int {
-  return 1
+  let value = 2
+  return value
 }

diff --git a/b.swift b/b.swift
--- a/b.swift
+++ b/b.swift
@@ -10,2 +10,2 @@
 ten
-eleven
+eleven!
"""

private func thread(_ id: String, _ path: String, _ line: Int?, side: String = "right", resolved: Bool = false) -> JSON {
  .object(["id": JSON(id), "path": JSON(path), "line": line.map { .number(Double($0)) } ?? .null,
           "side": JSON(side), "isResolved": .bool(resolved)])
}

@Suite struct ThreadsTests {
  private let files = Patch.parse(patch)

  @Test func aThreadSitsOnItsLineAndSide() {
    #expect(files[0].row(of: thread("a", "a.swift", 2)) == 3)
    #expect(files[0].row(of: thread("a", "a.swift", 2, side: "left")) == 2)
    // Outdated, off the diff, or in another file: listed apart.
    #expect(files[0].row(of: thread("a", "a.swift", nil)) == nil)
    #expect(files[0].row(of: thread("a", "a.swift", 90)) == nil)
    #expect(files[0].row(of: thread("a", "b.swift", 2)) == nil)
  }

  @Test func aPendingCommentSitsUnderItsLastLine() throws {
    let draft = try #require(files[0].draft(2...4, range: true))
    #expect(files[0].rows(ofDraft: draft) == 2...4)
    #expect(files[0].row(ofDraft: try #require(files[0].draft(2))) == 2)
  }

  @Test func steppingGoesDownTheDiffAndRound() {
    let stops = Stop.all([thread("late", "a.swift", 3), thread("gone", "z.swift", 1), thread("b", "b.swift", 11),
                          thread("early", "a.swift", 1), thread("old", "a.swift", nil)], in: files, placing: true)
    #expect(stops.map(\.thread) == ["old", "early", "late", "b", "gone"])
    #expect(Stop.step(stops, from: "late", file: "a.swift", in: files, by: 1)?.thread == "b")
    #expect(Stop.step(stops, from: "gone", file: nil, in: files, by: 1)?.thread == "old")
    #expect(Stop.step(stops, from: "old", file: "a.swift", in: files, by: -1)?.thread == "gone")
    // With nothing focused, it starts at the file on screen.
    #expect(Stop.step(stops, from: nil, file: "b.swift", in: files, by: 1)?.thread == "b")
    #expect(Stop.step(stops, from: nil, file: "a.swift", in: files, by: -1)?.thread == "late")
    #expect(Stop.step([], from: nil, file: nil, in: files, by: 1) == nil)
  }

  @Test func whoMayReplyResolveAndComment() {
    let access = Permissions(detail: ["capabilities": ["review": ["reply": true, "resolve": true, "inlineComment": true]],
                                      "viewerPermissions": ["comment": true, "resolve": true]])
    #expect(access.canReply && access.canCommentOnLines && access.canResolve([:]))
    #expect(!access.canResolve(["canResolve": false]))
    let reader = Permissions(detail: ["capabilities": access.host, "viewerPermissions": ["comment": false]])
    #expect(!reader.canReply && !reader.canCommentOnLines && !reader.canResolve([:]))
  }

  @Test func suggestionsAreTakenApartFromTheWords() {
    #expect(Remark.parts("Plain words.") == [.words("Plain words.")])
    #expect(Remark.parts("Try this:\n```suggestion\n  let a = 1\n```\nThanks.")
      == [.words("Try this:"), .suggestion(["  let a = 1"]), .words("Thanks.")])
    // GitLab says how far around the line it reaches.
    #expect(Remark.parts("```suggestion:-2+1\nx\n```") == [.suggestion(["x"], above: 2, below: 1)])
    // A suggestion quoted inside other code, or never closed, stays as written.
    let quoted = "````md\n```suggestion\nx\n```\n````"
    #expect(Remark.parts(quoted) == [.words(quoted)])
    #expect(Remark.parts("```suggestion\nx") == [.words("```suggestion\nx")])
    // One inside a fold is moved below it rather than breaking the fold.
    #expect(Remark.parts("<details>\n```suggestion\nx\n```\n</details>")
      == [.words("<details>\n</details>"), .suggestion(["x"])])
  }

  @Test func aSuggestionShowsOnlyLinesItSurelyReplaces() {
    let file = files[0]
    #expect(Remark.replaced(["  return 2"], above: nil, below: nil, in: file, row: 4) == 4...4)
    #expect(Remark.replaced(["  let value = 2", "  return value + 1"], above: nil, below: nil, in: file, row: 4) == 3...4)
    #expect(Remark.replaced(["  unknown()", "  return value"], above: nil, below: nil, in: file, row: 4) == nil)
    #expect(Remark.replaced(["x"], above: 1, below: 1, in: file, row: 3) == 1...4)
  }

  @Test func viewsGetRoomUnderTheirLines() {
    let file = files[0]
    let (plain, starts) = PatchText.render(file, marked: [])
    let (roomy, moved) = PatchText.render(file, marked: [3], slots: [3])
    #expect(roomy.length == plain.length + 1 && moved.count == starts.count)
    // Only what comes after the view moves, and a row still starts on its own text.
    #expect(moved[3] == starts[3] && moved[4] == starts[4] + 1)
    #expect((roomy.string as NSString).substring(from: moved[4]) == (plain.string as NSString).substring(from: starts[4]))
  }
}
