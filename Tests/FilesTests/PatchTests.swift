import Foundation
import Testing

@testable import Files

@Suite struct PatchTests {
  private let simple = """
    diff --git a/src/app.ts b/src/app.ts
    index 111..222 100644
    --- a/src/app.ts
    +++ b/src/app.ts
    @@ -1,4 +1,4 @@ function main()
     one
    -two
    +TWO
     three
     four
    """

  @Test func numbersBothSides() throws {
    let file = try #require(Patch.parse(simple).first)
    #expect(file.path == "src/app.ts")
    #expect(file.change == .modified)
    #expect(file.oldPath == nil)
    #expect(file.lines.map(\.old) == [1, 2, nil, 3, 4])
    #expect(file.lines.map(\.new) == [1, nil, 2, 3, 4])
    #expect(file.additions == 1 && file.deletions == 1)
    #expect(file.hunks.first?.context == "function main()")
  }

  @Test func readsNewDeletedRenamedAndBinaryFiles() {
    let files = Patch.parse(
      """
      diff --git a/new.txt b/new.txt
      new file mode 100644
      --- /dev/null
      +++ b/new.txt
      @@ -0,0 +1,2 @@
      +a
      +b
      \\ No newline at end of file
      diff --git a/old.txt b/old.txt
      deleted file mode 100644
      --- a/old.txt
      +++ /dev/null
      @@ -1 +0,0 @@
      -gone
      diff --git a/from here.txt b/to there.txt
      similarity index 100%
      rename from from here.txt
      rename to to there.txt
      diff --git a/logo.png b/logo.png
      Binary files a/logo.png and b/logo.png differ
      """)
    #expect(files.map(\.path) == ["new.txt", "old.txt", "to there.txt", "logo.png"])
    #expect(files.map(\.change) == [.added, .deleted, .renamed, .modified])
    #expect(files[0].lines.map(\.text) == ["a", "b"])
    #expect(files[0].lines.map(\.new) == [1, 2])
    #expect(files[1].lines.map(\.old) == [1])
    #expect(files[2].oldPath == "from here.txt")
    #expect(files[3].isBinary)
  }

  /// A removed line that starts `-- ` reads as `--- ` in a patch.
  @Test func keepsLinesThatLookLikeHeaders() throws {
    let file = try #require(Patch.parse("diff --git a/q.sql b/q.sql\n--- a/q.sql\n+++ b/q.sql\n@@ -1,2 +1,2 @@\n--- old comment\n+++ new\n x").first)
    #expect(file.lines.map(\.text) == ["-- old comment", "++ new", "x"])
    #expect(file.path == "q.sql")
  }

  @Test func splitsWindowsLineEndings() throws {
    let file = try #require(Patch.parse("diff --git a/a b/a\r\n--- a/a\r\n+++ b/a\r\n@@ -1 +1 @@\r\n-x\r\n+y\r\n").first)
    #expect(file.lines.map(\.text) == ["x", "y"])
  }

  @Test func marksTheFileThePatchWasCutIn() {
    let files = Patch.parse(simple + "\ndiff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1,9 +1,9 @@\n x\n+par\n\n[truncated]")
    #expect(files.map(\.isTruncated) == [false, true])
    #expect(files[1].lines.map(\.text) == ["x", "par"])
  }

  /// T3's gitPatchPath cases.
  @Test func unquotesNames() {
    #expect(Patch.unquote(#""caf\303\251/r\303\251sum\303\251.ts""#) == "café/résumé.ts")
    #expect(Patch.unquote(#""\360\237\232\200.ts""#) == "🚀.ts")
    #expect(Patch.unquote(#""quo\"te""#) == "quo\"te")
    #expect(Patch.unquote(#""tab\tfile""#) == "tab\tfile")
    #expect(Patch.unquote("with space.txt") == "with space.txt")
  }

  /// T3's diffFileOrder cases.
  @Test func putsSourceBeforeTestsAndGeneratedFiles() {
    let source = ["src/app.ts", "src/dist.ts", "src/testing.ts"]
    let tests = [
      "src/__tests__/app.ts", "src/app_test.go", "src/app.spec.tsx", "src/app.test.ts", "src/test_app.py", "test/app.ts", "tests/helpers/app.ts",
    ]
    let generated = [
      "apps/web/package-lock.json", "dist/app.js", "packages/core/vendor/lib.js", "pnpm-lock.yaml", "public/app.min.js", "src/__snapshots__/app.ts",
      "src/api.generated.ts", "src/app.test.ts.snap",
    ]
    let ordered = Patch.reviewOrder((generated + tests + source).reversed(), path: { $0 })
    let expected =
      source + tests.prefix(5) + ["src/__snapshots__/app.ts", "src/api.generated.ts", "src/app.test.ts.snap"] + tests.dropFirst(5) + generated.prefix(5)
    #expect(ordered == expected)
  }

  @Test func keepsATestWithItsDirectory() {
    let paths = ["server/device/Host.ts", "web/settings.ts", "server/ws.ts", "server/device/Host.test.ts", "web/settings.test.ts"]
    #expect(
      Patch.reviewOrder(paths, path: { $0 })
        == ["server/device/Host.ts", "server/device/Host.test.ts", "server/ws.ts", "web/settings.ts", "web/settings.test.ts"])
  }

  /// T3's changedFileKind cases.
  @Test(arguments: [
    ("App.xcworkspace/xcshareddata/swiftpm/Package.resolved", "generated"), ("go.work.sum", "generated"), ("MODULE.bazel.lock", "generated"),
    ("gen/user_pb.d.ts", "generated"), ("proto/user_pb2_grpc.pyi", "generated"), ("lib/models/user.freezed.dart", "generated"),
    ("Sources/Proto/user.pb.swift", "generated"), ("api/v1/zz_generated.deepcopy.go", "generated"), ("Models/User.g.cs", "generated"),
    ("Program.cs", "code"), ("src/types.pyi", "code"), ("src/contest.py", "code"), ("polls/Tests.py", "tests"), ("polls/contests.py", "code"),
    ("codex-rs/core/src/session/tests.rs", "tests"), ("src/host/ut_host/SearchTests.cpp", "tests"), ("Source/WebCore/svg/SVGTests.cpp", "code"),
    ("lldb/source/Utility/FileSpec.cpp", "code"), ("clang/unittests/Format/FormatTestComments.cpp", "tests"), ("unittests/README.md", "docs"),
    ("docs/python_unittest.md", "docs"), ("test/fixtures/pr.json", "mocks"), ("src/MockTransport.ts", "mocks"), ("pnpm-lock.yaml", "generated"),
    ("convex/_generated/api.d.ts", "generated"), ("src/agent.eval.ts", "tests"), ("packages/parser/test.js", "tests"), ("src/Spec.TSX", "tests"),
    ("scripts/test.json", "code"), ("src/latest.ts", "code"), ("__mocks__/Button.stories.tsx", "mocks"), ("README.md", "docs"), ("README", "docs"),
    ("LICENCE", "docs"), ("crates/bevy_ecs/LICENSE-APACHE", "docs"), ("bin/license-check", "code"), ("__fixtures__/README", "mocks"),
    ("src/License.ts", "code"), ("bin/readme-tool", "code"),
  ])
  func classifies(_ path: String, _ kind: String) {
    #expect("\(Patch.kind(of: path))" == kind)
  }
}

@Suite struct LineTextTests {
  private func words(_ text: String, _ ranges: [Range<Int>]) -> [String] {
    ranges.map { String(decoding: Array(text.utf16)[$0], as: UTF16.self) }
  }

  @Test func findsChangedWords() {
    let old = "  madeAt: number;"
    let new = "  madeAt: Date;"
    let changed = LineText.changedWords(old, new)
    #expect(words(old, changed.old) == ["number"])
    #expect(words(new, changed.new) == ["Date"])
  }

  @Test func joinsWordsAcrossASpace() {
    let changed = LineText.changedWords("let value = 1", "let value = 1 // the first")
    #expect(changed.old.isEmpty)
    #expect(words("let value = 1 // the first", changed.new) == [" // the first"])
  }

  @Test func leavesUnlikeLinesAlone() {
    let changed = LineText.changedWords("return counter", "import Foundation")
    #expect(changed.old.isEmpty && changed.new.isEmpty)
  }

  @Test func wrapsAfterSpacesAndCoversTheWholeLine() {
    let line = "one two three four five six seven eight nine ten"
    let rows = LineText.wrap(line, columns: 12)
    #expect(rows.map(\.count).reduce(0, +) == line.utf16.count)
    #expect(rows.allSatisfy { $0.count <= 12 })
    #expect(rows.first == 0..<8)
    #expect(LineText.wrap("short", columns: 80) == [0..<5])
    #expect(LineText.wrap("", columns: 80) == [0..<0])
    #expect(LineText.wrap(String(repeating: "x", count: 25), columns: 10).map(\.count) == [10, 10, 5])
  }

  @Test func countsTabsAndWideCharacters() {
    #expect(LineText.wrap("\t\t\tabc", columns: 12).count == 2)
    #expect(LineText.wrap(String(repeating: "漢", count: 10), columns: 10).map(\.count) == [5, 5])
    // The halves of a pair stay together.
    #expect(LineText.wrap(String(repeating: "😀", count: 6), columns: 8).allSatisfy { $0.count % 2 == 0 })
  }

  @Test func splitsLinesAsEditorsDo() {
    #expect(TextLines.split("a\r\nb\rc\nd") == ["a", "b", "c", "d"])
    #expect(TextLines.split("a\n") == ["a", ""])
    let index = LineIndex("a\r\nbb\rc\n")
    #expect(index.starts == [0, 3, 6, 8])
    #expect(index.line(at: 4) == 2)
    #expect(index.range(of: 2, length: 8) == NSRange(location: 3, length: 3))
  }
}

@Suite struct DiffRowTests {
  /// Line 10 of 30 changed, with three lines around it.
  private func file(contents: Bool) -> DiffFile {
    let patch = "diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -7,7 +7,7 @@\n l7\n l8\n l9\n-l10\n+L10\n l11\n l12\n l13"
    var file = DiffFile(patch: Patch.parse(patch)[0])
    if contents { file.contents = .init(new: (1...30).map { "l\($0)" }, tokens: []) }
    return file
  }

  private func text(_ row: DiffRow) -> String {
    switch row.kind {
    case .line: [row.left, row.right].map { $0?.line.text ?? "·" }.joined(separator: "|")
    case .gap(let gap, let hidden, _): "gap \(gap) \(hidden.map(String.init) ?? "?")"
    case .comment(let id): "comment \(id)"
    case .note(let text, _): text
    case .image: "picture"
    case .hunk: "hunk"
    case .file: "file"
    }
  }

  private func rows(_ file: DiffFile, reveals: [Int: Reveal] = [:], split: Bool = false, canExpand: Bool = true, comments: [LineAnchor: [String]] = [:])
    -> [String]
  {
    DiffRow.rows(of: file, at: 0, reveals: reveals, comments: comments, options: .init(split: split, canExpand: canExpand)).map(text)
  }

  @Test func aChangedPictureShowsWhereItCanBeRead() {
    var patch = PatchFile(path: "a.png")
    patch.isBinary = true
    func rows(_ shows: Bool) -> [String] {
      DiffRow.rows(of: DiffFile(patch: patch), at: 0, reveals: [:], comments: [:], options: .init(showsPictures: shows)).map(text)
    }
    #expect(rows(true) == ["picture"] && rows(false) == ["Binary file"])
  }

  @Test func offersTheUnchangedLines() {
    let folded = rows(file(contents: false))
    #expect(folded.first == "gap 0 6")
    // Three lines follow the change, so the file may go on.
    #expect(folded.last == "gap 1 ?")
    #expect(rows(file(contents: true)).last == "gap 1 17")
  }

  @Test func unfoldsFromEitherEnd() {
    let shown = rows(file(contents: true), reveals: [0: Reveal(top: 1, bottom: 2), 1: Reveal(top: 2)])
    #expect(Array(shown.prefix(4)) == ["l1|·", "gap 0 3", "l5|·", "l6|·"])
    #expect(Array(shown.suffix(3)) == ["l14|·", "l15|·", "gap 1 15"])
    #expect(rows(file(contents: true), reveals: [0: Reveal(top: .max / 4)]).first == "l1|·")
  }

  @Test func pairsRemovedAndAddedLinesSideBySide() {
    let split = rows(file(contents: false), split: true, canExpand: false)
    #expect(split == ["hunk", "l7|l7", "l8|l8", "l9|l9", "l10|L10", "l11|l11", "l12|l12", "l13|l13"])
  }

  @Test func showsCommentsUnderTheirLine() {
    let shown = rows(file(contents: false), comments: [LineAnchor(path: "f", isOld: true, line: 10): ["a"], LineAnchor(path: "f", isOld: false, line: 10): ["b"]])
    #expect(shown.firstIndex(of: "comment a") == shown.firstIndex(of: "l10|·").map { $0 + 1 })
    #expect(shown.firstIndex(of: "comment b") == shown.firstIndex(of: "L10|·").map { $0 + 1 })
  }

  @Test func saysWhyThereIsNothingToShow() {
    let binary = DiffFile(patch: Patch.parse("diff --git a/a.png b/a.png\nBinary files a/a.png and b/a.png differ")[0])
    #expect(rows(binary) == ["Binary file"])
    let renamed = DiffFile(patch: Patch.parse("diff --git a/a b/b\nrename from a\nrename to b")[0])
    #expect(rows(renamed) == ["Renamed without changes"])
  }

  @Test func paintsBothSidesAndTheChangedWords() {
    let file = DiffFile.painted(Patch.parse("diff --git a/a.ts b/a.ts\n--- a/a.ts\n+++ b/a.ts\n@@ -1 +1 @@\n-const a = 1\n+const a = 2")[0])
    #expect(file.tokens.map { $0.map(\.kind) } == [[.keyword, .number], [.keyword, .number]])
    #expect(file.words == [[10..<11], [10..<11]])
  }
}
