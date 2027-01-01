import O2Core
import Testing

@testable import Files

struct FileTabTests {
  private func file(_ path: String) -> Panel { Panel(.file, path, title: path) }
  private struct Tabs {
    var open: [Panel] = []
    var preview: Panel.ID?
  }
  private func open(_ path: String, _ preview: Bool, _ tabs: inout Tabs) {
    let next = FileTabs.opened(file(path), in: tabs.open, preview: preview, previewId: tabs.preview)
    tabs = Tabs(open: next.open, preview: next.previewId)
  }

  // T3's rightPanelStore test of preview tabs.
  @Test func aPreviewIsReplacedAndAKeptFileStays() {
    var tabs = Tabs()
    open("src/index.ts", true, &tabs)
    open("README.md", true, &tabs)
    #expect(tabs.open.map(\.value) == ["README.md"])
    open("README.md", false, &tabs)
    open("src/app.ts", true, &tabs)
    open("README.md", true, &tabs)
    open("package.json", true, &tabs)
    #expect(tabs.open.map(\.value) == ["README.md", "package.json"])
    #expect(tabs.preview == file("package.json").id)
    open("package.json", false, &tabs)
    #expect(tabs.preview == nil)
    open("src/other.ts", true, &tabs)
    #expect(tabs.open.map(\.value) == ["README.md", "package.json", "src/other.ts"])
  }

  @Test func theLoneFilesTabGivesWay() {
    let next = FileTabs.opened(file("a"), in: [Panel(.files), .branchChanges], preview: true, previewId: nil)
    #expect(next.open.map(\.kind) == [.changes, .file])
  }

  @Test func aPreviewThatWasClosedIsForgotten() {
    let next = FileTabs.opened(file("b"), in: [file("kept")], preview: false, previewId: file("gone").id)
    #expect(next.previewId == nil && next.open.count == 2)
  }
}

struct BreadcrumbTests {
  @Test func theProjectStandsInFrontOfItsOwnFiles() {
    let crumbs = Breadcrumbs.crumbs(project: "harbor", path: "src/sync/queue.ts")
    #expect(crumbs.map(\.label) == ["harbor", "src", "sync", "queue.ts"])
    #expect(crumbs.map(\.folder) == ["", "src", "src/sync", "src/sync"])
    #expect(Breadcrumbs.crumbs(project: "harbor", path: "/etc/hosts").map(\.path) == ["/etc", "/etc/hosts"])
  }
}

// T3's delimitedPreview.test.ts, the cases of a file read whole.
struct DelimitedTests {
  @Test func quotesSeparatorsAndBlankCells() {
    let table = Delimited.parse("\u{feff}name,notes,empty\r\n\"A, B\",\"say \"\"hi\"\"\nagain\",\r\n", separator: ",")
    #expect(table == Delimited(rows: [["name", "notes", "empty"], ["A, B", "say \"hi\"\nagain", ""]], isTruncated: false))
    #expect(Delimited.parse("one\ttwo\n\tthree", separator: "\t").rows == [["one", "two"], ["", "three"]])
  }

  @Test func semicolonsAreFoundOutsideQuotes() {
    #expect(Delimited.parse("Item;Price, EUR;Notes\nBolt;12,50;\"Blue; large\"", separator: ",").rows == [["Item", "Price, EUR", "Notes"], ["Bolt", "12,50", "Blue; large"]])
    #expect(Delimited.parse("a;b\r\n1;2,5", separator: ",").rows == [["a", "b"], ["1", "2,5"]])
    #expect(Delimited.parse("name,notes\nAlice,\"a;b;c\"", separator: ",").rows == [["name", "notes"], ["Alice", "a;b;c"]])
  }

  @Test func longTablesAreCut() {
    let table = Delimited.parse("a\nb\nc\n", separator: ",", maxRows: 2)
    #expect(table.rows == [["a"], ["b"]] && table.isTruncated)
    #expect(Delimited.separator("x.tsv") == "\t" && Delimited.separator("x.txt") == nil)
  }
}

struct TestFileTests {
  @Test(arguments: [
    "polls/Tests.py", "codex-rs/core/src/session/tests.rs", "src/host/ut_host/SearchTests.cpp", "clang/unittests/Format/FormatTestComments.cpp",
    "test/fixtures/pr.json", "src/MockTransport.ts", "src/agent.eval.ts", "packages/parser/test.js", "src/Spec.TSX", "__mocks__/Button.stories.tsx",
    "__fixtures__/README", "Tests/FilesTests/PatchTests.swift",
  ]) func isATest(path: String) { #expect(TestFiles.isTest(path)) }

  @Test(arguments: [
    "Sources/Proto/user.pb.swift", "go.work.sum", "src/contest.py", "polls/contests.py", "Source/WebCore/svg/SVGTests.cpp",
    "lldb/source/Utility/FileSpec.cpp", "unittests/README.md", "scripts/test.json", "src/latest.ts", "bin/license-check", "README.md",
    "convex/_generated/api.d.ts",
  ]) func isNot(path: String) { #expect(!TestFiles.isTest(path)) }
}

struct DiffSourceTests {
  @Test func theSourcePickedLastIsWhatATabStartsOn() {
    #expect(DiffDefault.source("", remembered: "uncommitted", hasThread: true) == .uncommitted)
    #expect(DiffDefault.source("", remembered: "latest", hasThread: false) == .branch(base: nil))
    #expect(DiffDefault.source("commit abc", remembered: "uncommitted", hasThread: true) == .commit("abc"))
    #expect(DiffDefault.value(picking: .commit("abc")) == nil && DiffDefault.value(picking: .turn(thread: "t", number: 2)) == nil)
    #expect(DiffDefault.value(picking: .branch(base: nil)) == "")
  }
}
