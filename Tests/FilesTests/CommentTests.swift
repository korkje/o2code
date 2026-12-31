import O2Core
import Testing

@testable import Files

@Suite struct ReviewCommentTests {
  private var lines: [PatchLine] {
    Patch.parse("diff --git a/src/app.ts b/src/app.ts\n--- a/src/app.ts\n+++ b/src/app.ts\n@@ -1,4 +1,4 @@\n one\n-two\n+TWO\n three\n four")[0].lines
  }

  /// T3's case for a selection across both sides.
  @Test func quotesTheSelectedRowsAsADiff() {
    let comment = ReviewComment.diff(
      path: "src/app.ts", sectionId: "turn:2", sectionTitle: "Turn 2", lines: Array(lines[1...2]), indexes: 1...2, text: " Keep this compatible. ")
    #expect(comment.diff == "@@ -2,1 +2,1 @@\n-two\n+TWO")
    #expect(comment.rangeLabel == "2")
    #expect(comment.text == "Keep this compatible.")
    #expect(comment.fenceLanguage == "diff")
    #expect(comment.label == "app.ts L2")
  }

  @Test func marksLinesThatAllChangedTheSameWay() {
    let added = ReviewComment.rangeLabel([lines[2]])
    #expect(added == "+2")
    #expect(ReviewComment.rangeLabel(Array(lines[3...4])) == "3 to 4")
    let removed = ReviewComment.diff(path: "a", sectionId: "branch", sectionTitle: "Changes", lines: [lines[1]], indexes: 1...1, text: "")
    #expect(removed.rangeLabel == "-2")
    #expect(removed.label == "a L2 (before)")
    // A side with no lines names the line before the change.
    #expect(removed.diff == "@@ -2,1 +1,0 @@\n-two")
  }

  @Test func givesEachUnbrokenRunItsOwnHeader() {
    #expect(ReviewComment.excerpt([lines[0], lines[4]]) == "@@ -1,1 +1,1 @@\n one\n@@ -4,1 +4,1 @@\n four")
  }

  @Test func quotesFileLines() {
    let comment = ReviewComment.file(path: "src/a.swift", lines: ["a", "b", "c"], from: 3, to: 2, text: "")
    #expect(comment.sectionId == "file:src/a.swift")
    #expect(comment.sectionTitle == "File excerpt")
    #expect(comment.rangeLabel == "L2 to L3")
    #expect(comment.diff == "b\nc")
    #expect(comment.startIndex == 1 && comment.endIndex == 2)
    #expect(comment.fenceLanguage == "swift")
    #expect(comment.label == "a.swift L2 to L3")
    #expect(ReviewComment.fenceLanguage(path: ".env") == "env")
    #expect(ReviewComment.fenceLanguage(path: "Makefile") == "text")
  }

  @Test func attachesWithT3sFields() throws {
    let comment = ReviewComment.file(path: "a.md", lines: ["x"], from: 1, to: 1, text: "Why?")
    let context = comment.context()
    #expect(context.kind == "review-comment")
    #expect(context.id.wholeMatch(of: /review-comment_[a-z0-9-]+/) != nil)
    #expect(
      context.fields.keys.sorted()
        == ["diff", "endIndex", "fenceLanguage", "filePath", "rangeLabel", "sectionId", "sectionTitle", "startIndex", "text"])
    #expect(ReviewComment(context) == comment)
    #expect(comment.context(id: context.id).id == context.id)
  }

  @Test func cutsWhatIsTooLong() {
    let long = String(repeating: "x", count: 100)
    let cut = ReviewComment.clamp(long, 50)
    #expect(cut.utf16.count == 50)
    #expect(cut.hasSuffix("\n… truncated …"))
    #expect(ReviewComment.clamp("short", 50) == "short")
  }

  @Test func findsTheLineToShowItUnder() {
    let onRemoved = ReviewComment.diff(path: "src/app.ts", sectionId: "branch", sectionTitle: "Changes", lines: [lines[1]], indexes: 1...1, text: "")
    #expect(onRemoved.anchor == LineAnchor(path: "src/app.ts", isOld: true, line: 2))
    let onRun = ReviewComment.diff(path: "src/app.ts", sectionId: "branch", sectionTitle: "Changes", lines: Array(lines[0...3]), indexes: 0...3, text: "")
    #expect(onRun.anchor == LineAnchor(path: "src/app.ts", isOld: false, line: 3))
    #expect(ReviewComment.file(path: "a", lines: ["x", "y"], from: 1, to: 2, text: "").anchor == LineAnchor(path: "a", isOld: false, line: 2))
  }
}

@Suite struct FileLinkTests {
  private let folder = "/Users/me/repo"

  private func parse(_ href: String) -> String? {
    FileLink.parse(href, folder: folder).map { target in
      target.path + (target.line.map { ":\($0)" } ?? "") + (target.endLine.map { "-\($0)" } ?? "")
    }
  }

  @Test(arguments: [
    ("src/main.ts", "src/main.ts"),
    ("script.ts:10", "script.ts:10"),
    ("src/main.ts:12:5", "src/main.ts:12"),
    ("src/main.ts:42-64", "src/main.ts:42-64"),
    ("src/main.ts#L18C2", "src/main.ts:18"),
    ("src/main.ts#L12C5-L14C2", "src/main.ts:12-14"),
    ("/Users/me/repo/src/http.ts#L42-L64", "src/http.ts:42-64"),
    ("./docs/../README.md", "README.md"),
    ("../other/notes.md:3", "/Users/me/other/notes.md:3"),
    ("~/notes.md", "/Users/me/notes.md"),
    ("file:///Users/me/repo/a%20b.txt", "a b.txt"),
    ("Pipfile", "Pipfile"),
    (".gitignore:3", ".gitignore:3"),
    ("docs/My%20File.md", "docs/My File.md"),
    ("app/(marketing)/page.tsx:12", "app/(marketing)/page.tsx:12"),
    ("pages/posts/%5Bid%5D.tsx", "pages/posts/[id].tsx"),
    ("/tmp/artifacts/only.txt", "/tmp/artifacts/only.txt"),
  ])
  func opensFiles(_ href: String, _ expected: String) {
    #expect(parse(href) == expected)
  }

  @Test(arguments: [
    "https://example.com/docs", "TODO:12", "me@example.com", "mailto:me@example.com", "sandbox://server/share/notes.txt", "example.com/path",
    "example.com", "#heading", "/settings", "t3-thread://x",
  ])
  func leavesOtherLinksAlone(_ href: String) {
    #expect(parse(href) == nil)
  }
}

/// T3's serializeComposerFileLink cases.
@Suite struct MentionTests {
  @Test(arguments: [
    ("docs/My File (draft).md", "[My File (draft).md](docs/My%20File%20%28draft%29.md)"),
    ("C:\\repo\\src\\index.ts", "[index.ts](C:%5Crepo%5Csrc%5Cindex.ts)"),
    ("pkg/__init__.py", "[\\_\\_init\\_\\_.py](pkg/__init__.py)"),
    ("app/[id]/page.tsx", "[page.tsx](app/%5Bid%5D/page.tsx)"),
    ("Makefile", "[Makefile](./Makefile)"),
  ])
  func writesALinkToTheFile(_ path: String, _ link: String) {
    #expect(FileMenu.link(path) == link)
  }
}
