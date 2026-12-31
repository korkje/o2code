import T3Kit
import Testing

@testable import Files

@Suite struct TreeTests {
  private func entry(_ path: String, _ isDirectory: Bool = false, ignored: Bool = false) -> WorkspaceEntry {
    WorkspaceEntry(path: path, isDirectory: isDirectory, isIgnored: ignored)
  }

  @Test func listsFoldersFirstWithNumbersInOrder() {
    let listed = ["": [entry("b10.txt"), entry("b2.txt"), entry("zed", true), entry("Alpha", true)]]
    #expect(TreeStore.rows(listed: listed, expanded: []).map(\.name) == ["Alpha", "zed", "b2.txt", "b10.txt"])
  }

  @Test func mergesChainsOfSingleFolders() {
    let listed = [
      "": [entry("src", true)], "src": [entry("src/main", true)], "src/main": [entry("src/main/a.ts")],
    ]
    let rows = TreeStore.rows(listed: listed, expanded: ["src", "src/main"])
    #expect(rows.map(\.name) == ["src/main", "a.ts"])
    #expect(rows.map(\.depth) == [0, 1])
    #expect(rows[0].path == "src/main" && rows[0].isOpen)
  }

  @Test func dimsWhatIsIgnoredAndItsContents() {
    let listed = ["": [entry("build", true, ignored: true)], "build": [entry("build/out")]]
    #expect(TreeStore.rows(listed: listed, expanded: ["build"]).map(\.isIgnored) == [true, true])
  }

  @Test func showsMatchesUnderTheirFolders() {
    let rows = TreeStore.rows(found: [entry("docs/notes.md"), entry("src/a/b.ts")])
    #expect(rows.map(\.name) == ["docs", "notes.md", "src/a", "b.ts"])
  }
}

@Suite struct SearchTests {
  @Test func groupsByFileInTheOrderFound() {
    let matches = [("b", 1), ("a", 2), ("b", 3)].map { ContentMatch(path: $0.0, line: $0.1, text: "", ranges: []) }
    let groups = ContentSearch.grouped(matches)
    #expect(groups.map(\.path) == ["b", "a"])
    #expect(groups[0].matches.map(\.line) == [1, 3])
  }

  @Test func cutsALineAroundItsMatches() {
    let pieces = ContentSearch.pieces("    add(add)", ranges: [8..<11, 4..<7])
    #expect(pieces.map(\.text) == ["add", "(", "add", ")"])
    #expect(pieces.map(\.isMatch) == [true, false, true, false])
    // Overlapping and out of range ones are tidied.
    #expect(ContentSearch.pieces("abc", ranges: [0..<2, 1..<9]).map(\.isMatch) == [true])
    let far = ContentSearch.pieces(String(repeating: "x", count: 500) + "hit", ranges: [500..<503])
    #expect(far.first?.text == "…")
    #expect(far.last?.text == "hit")
  }

  @Test func readsMatchesFromTheServer() {
    let match = ContentMatch(["path": "a.ts", "lineNumber": 3, "lineContent": "add", "matchRanges": [["start": 0, "end": 3]]])
    #expect(match?.ranges == [0..<3])
    #expect(match?.id == "a.ts:3")
  }
}

@Suite struct SourceTests {
  @Test(arguments: [
    ("", ChangeSource.branch(base: nil)), ("branch origin/next", .branch(base: "origin/next")), ("uncommitted", .uncommitted), ("latest", .latestTurn),
    ("thread-1 4", .turn(thread: "thread-1", number: 4)), ("commit abc123", .commit("abc123")),
  ])
  func readsTabValues(_ value: String, _ source: ChangeSource) {
    #expect(ChangeSource(value) == source)
    #expect(ChangeSource(source.value) == source)
  }

  @Test func ignoresValuesItDoesNotKnow() {
    #expect(ChangeSource("something else") == .branch(base: nil))
  }

  @Test func namesRevisionsAsT3Does() {
    // The length is JavaScript's, so a pair counts twice.
    #expect(FileRevision.of("") == "0:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    #expect(FileRevision.of("😀").hasPrefix("2:"))
  }

  @Test func readsT3sReasonForRefusing() {
    let cause: JSON = [["_tag": "Fail", "error": ["failure": "changed_on_disk"]]]
    #expect(FileProblem.failure(ConnectionError.rejected(cause)) == "changed_on_disk")
    #expect(FileProblem.message(ConnectionError.rejected([["error": ["failure": "binary_file"]]])) == "The file is binary and cannot be displayed as text.")
  }
}
