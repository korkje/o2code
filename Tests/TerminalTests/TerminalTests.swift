import Foundation
import O2Core
import T3Kit
import Testing
@testable import Terminal

@MainActor private func tabs(_ placement: Placement, panel: String? = nil) -> Tabs {
  let tabs = Tabs()
  tabs.launch = Launch(thread: "thread", root: "/project", worktree: nil)
  tabs.thread = "server thread"
  tabs.panel = panel
  tabs.placement = placement
  return tabs
}

private func summary(_ id: String) -> JSON {
  ["threadId": "thread", "terminalId": .string(id), "cwd": "/project", "worktreePath": .null, "label": .string("Label \(id)")]
}

private func snapshot(_ ids: [String], manager: String = "m") -> JSON {
  ["type": "snapshot", "managerId": .string(manager), "terminals": .array(ids.map(summary))]
}

@MainActor struct TerminalTests {
  @Test func fillsVacancies() {
    #expect(nextID(["term-1", "term-2", "term-3"]) == "term-4")
    #expect(nextID(["term-1", "term-3"]) == "term-2")
    #expect(nextID(["term-2", "term-3"]) == "term-1")
    #expect(nextID(["terminal-1-" + UUID().uuidString, "term-2-other"]) == "term-2")
  }

  @Test func location() {
    let launch = Launch(thread: "thread", root: "/project", worktree: "/checkout")
    let fresh = launch.request("term-1", summary: nil)
    #expect(fresh["cwd"] == "/checkout")
    #expect(fresh["env"]?["T3CODE_PROJECT_ROOT"] == "/project")
    #expect(fresh["env"]?["T3CODE_WORKTREE_PATH"] == "/checkout")
    let known = launch.request("term-1", summary: ["cwd": "/project", "worktreePath": .null])
    #expect(known["cwd"] == "/project")
    #expect(known["worktreePath"] == .null)
    #expect(known["env"]?["T3CODE_WORKTREE_PATH"] == nil)
  }

  @Test func replay() {
    var cursor = Cursor()
    let initial = !cursor.snapshot(["sequence": 3, "sessionGeneration": "a"])
    #expect(initial)
    let duplicate = !cursor.accepts(["sequence": 3])
    #expect(duplicate)
    let advanced = cursor.accepts(["sequence": 5])
    #expect(advanced)
    #expect(cursor.fields["afterSequence"] == 5)
    let incremental = cursor.snapshot(["incremental": true, "sequence": 7, "sessionGeneration": "a"])
    #expect(incremental)
    let stale = !cursor.accepts(["sequence": 6])
    #expect(stale)
    let rotated = !cursor.snapshot(["sequence": 1, "sessionGeneration": "b"])
    #expect(rotated)
    let newOutput = cursor.accepts(["sequence": 2])
    #expect(newOutput)
    let legacy = !cursor.snapshot(["history": "legacy"])
    #expect(legacy)
    #expect(cursor.fields.isEmpty)
  }

  @Test func aMissingFolderIsSaidInWords() {
    let cause: JSON = [["_tag": "Fail", "error": ["_tag": "TerminalCwdNotFoundError", "cwd": "/gone"]]]
    #expect(terminalFailure(ConnectionError.rejected(cause)) == "Terminal folder does not exist: /gone. Restore the folder at this path before retrying.")
    #expect(terminalFailure(ConnectionError.rejected([["error": ["message": "No."]]])) == "No.")
  }

  @Test func paste() {
    let text = String(repeating: "a", count: 65_535) + "😀\r\n"
    let parts = writes(text)
    #expect(parts.count == 2)
    #expect(parts.first?["plainWrite"] == "start")
    #expect(parts.last?["plainWrite"] == "end")
    #expect(parts.compactMap { $0["data"]?.string }.joined() == text)
    let wrapped = writes("\u{1b}[200~" + text + text + "\u{1b}[201~")
    #expect(wrapped.map { $0["bracketedPaste"] } == ["start", "continue", "end"])
    #expect(writes("ø") == [["data": "ø"]])
  }

  @Test func selection() {
    let context = selectionContext("\r\nabc\r\n\r\nxyz\n", lines: 7...9, id: "term-2", label: "Shell")
    #expect(context?.label == "Shell lines 7-9")
    #expect(context?.fields["text"] == "abc\n\nxyz")
    #expect(context?.fields["terminalId"] == "term-2")
    #expect(context?.fields["terminalLabel"] == "Shell")
    #expect(context?.fields["lineStart"] == 7)
    #expect(context?.fields["lineEnd"] == 9)
    #expect(selectionContext("x", lines: 3...3, id: "term-1", label: "Shell")?.label == "Shell line 3")
    #expect(selectionContext("\n", lines: 1...1, id: "term-2", label: "Shell") == nil)
    #expect(selectionContext(String(repeating: "a", count: 64_001), lines: 1...1, id: "term-2", label: "Shell") == nil)
  }

  @Test func selectedRowsFollowWrapping() {
    // Blank rows dragged over at both ends add only newlines.
    let trimmed = selectedRows(["", "abc", "", "xyz", ""], column: 0, width: 80) { _ in false }
    #expect(trimmed?.start == 1 && trimmed?.end == 3)
    // A first line wrapped over rows 0–2 pushes the next line to row 3.
    let wrapped = selectedRows([String(repeating: "a", count: 25), "b"], column: 0, width: 10) { $0 == 1 || $0 == 2 }
    #expect(wrapped?.start == 0 && wrapped?.end == 3)
    // One line starting late on its row runs into the rows below.
    let one = selectedRows([String(repeating: "a", count: 12)], column: 8, width: 10) { _ in true }
    #expect(one?.start == 0 && one?.end == 1)
    #expect(selectedRows(["", ""], column: 0, width: 10) { _ in false } == nil)
  }

  @Test func restoresOnlyLiveSessions() {
    let tabs = tabs(Placement())
    for _ in 0..<3 { tabs.add() }
    tabs.restore(.init(groups: [.init(ids: ["term-1", "term-4", "term-2"], stacked: true)], selected: "term-2"))
    #expect(tabs.selected == "term-2")
    #expect(tabs.group?.items.map(\.id) == ["term-1", "term-2"])
    #expect(tabs.groups.count == 2)
    tabs.remove("term-2")
    #expect(tabs.selected == "term-1")
  }

  @Test func splitsAndCycle() {
    let tabs = tabs(Placement())
    tabs.add()
    for _ in 0..<5 { tabs.add(stacked: true) }
    #expect(tabs.group?.items.count == 4)
    #expect(tabs.group?.stacked == true)
    tabs.add()
    tabs.cycle(1)
    #expect(tabs.selected == "term-1")
    tabs.cycle(-1)
    #expect(tabs.selected == "term-5")
    tabs.remove("term-5")
    #expect(tabs.selected == "term-4")
    #expect(tabs.groups.count == 1)
  }

  @Test func closingInTheMiddlePicksTheNext() {
    let tabs = tabs(Placement())
    tabs.add()
    tabs.add(stacked: false)
    tabs.add(stacked: false)
    tabs.select("term-2")
    tabs.close("term-2")
    #expect(tabs.selected == "term-3")
    tabs.close("term-3")
    #expect(tabs.selected == "term-1")
  }

  @Test func theLastCloseEmpties() {
    let tabs = tabs(Placement())
    var emptied = 0
    tabs.emptied = { emptied += 1 }
    tabs.add()
    tabs.add()
    tabs.close("term-2")
    #expect(emptied == 0)
    tabs.receive(["type": "remove", "threadId": "thread", "terminalId": "term-1"])
    #expect(emptied == 1)
    tabs.remove("term-1")
    #expect(emptied == 1)
  }

  @Test func theServerListDecides() {
    let tabs = tabs(Placement())
    tabs.receive(snapshot(["term-2", "term-1"]))
    #expect(tabs.all.map(\.id) == ["term-1", "term-2"])
    #expect(tabs.all.first?.label == "Label term-1")
    // Another client closed one while the connection was down.
    tabs.receive(snapshot(["term-2"]))
    #expect(tabs.all.map(\.id) == ["term-2"])
    // A restarted server knows none of them, and attaching brings the shell back.
    tabs.receive(snapshot([], manager: "new"))
    #expect(tabs.all.map(\.id) == ["term-2"])
  }

  @Test func aRequestedTerminalIsSelectedOnceItIsHere() {
    let placement = Placement()
    let drawer = tabs(placement)
    drawer.receive(snapshot(["term-1"]))
    let taken = drawer.take("term-2")
    #expect(!taken)
    drawer.receive(["type": "upsert", "terminal": summary("term-2")])
    #expect(drawer.selected == "term-1")
    let later = drawer.take("term-2")
    #expect(later)
    #expect(drawer.selected == "term-2")
    // One in a tab on the right is found there.
    placement.panels["server thread"] = ["terminal a": .init(ids: ["term-3"], stacked: false)]
    #expect(placement.holder("server thread", of: "term-3") == "terminal a")
    #expect(placement.holder("server thread", of: "term-2") == nil)
  }

  @Test func anEmptyListStartsOneTerminal() {
    let tabs = tabs(Placement())
    tabs.receive(snapshot([]))
    #expect(tabs.all.map(\.id) == ["term-1"])
  }

  @Test func tabsOnTheRightKeepTheirOwn() {
    let placement = Placement()
    let drawer = tabs(placement)
    drawer.receive(snapshot(["term-1"]))
    let panel = tabs(placement, panel: "terminal a")
    panel.receive(snapshot(["term-1"]))
    // Not the drawer's terminal, and not its id.
    #expect(panel.all.map(\.id) == ["term-2"])
    drawer.receive(["type": "upsert", "terminal": summary("term-2")])
    #expect(drawer.all.map(\.id) == ["term-1"])
    panel.add(stacked: true)
    #expect(panel.groups.count == 1)
    #expect(panel.all.map(\.id) == ["term-2", "term-3"])
    #expect(placement.panels["server thread"]?["terminal a"] == .init(ids: ["term-2", "term-3"], stacked: true))
    drawer.add()
    #expect(drawer.all.map(\.id) == ["term-1", "term-4"])
    // Closing the tab gives its terminals back to the drawer.
    drawer.receive(["type": "upsert", "terminal": summary("term-3")])
    placement.keep("server thread", open: [])
    drawer.loaded = true
    drawer.sync()
    #expect(drawer.all.map(\.id).sorted() == ["term-1", "term-2", "term-3", "term-4"])
  }

  @Test func aTabCanTakeARunningTerminal() {
    let placement = Placement()
    let panel = tabs(placement, panel: "terminal term-7")
    panel.receive(snapshot(["term-7"]), preferred: "term-7")
    #expect(panel.all.map(\.id) == ["term-7"])
    let drawer = tabs(placement)
    drawer.receive(snapshot(["term-7"]))
    #expect(drawer.all.map(\.id) == ["term-1"])
  }

  @Test func palettes() {
    #expect(palette(dark: true).count == 16)
    #expect(palette(dark: false).count == 16)
    // Text colours must read on white and on the dark background (WCAG contrast).
    func luminance(_ rgb: Int) -> Double {
      let parts = [rgb >> 16, (rgb >> 8) & 255, rgb & 255].map { value -> Double in
        let c = Double(value) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
    }
    func contrast(_ a: Int, _ b: Int) -> Double {
      let (x, y) = (luminance(a), luminance(b))
      return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    for (index, color) in palette(dark: false).enumerated() {
      #expect(contrast(color, 0xffffff) >= 4, "light \(index)")
      // Black and bright black are dark on purpose.
      if index != 0 && index != 8 { #expect(contrast(color, 0x000000) >= 4, "black on light \(index)") }
    }
    // Black in dark is a background more than text.
    for (index, color) in palette(dark: true).enumerated() where index != 0 { #expect(contrast(color, 0x1e1e1e) >= 4.5, "dark \(index)") }
  }
}

// T3's cases from apps/web/src/terminal-links.test.ts.
struct LinkTests {
  private func texts(_ line: String) -> [String] { terminalLinks(line).map(\.text) }

  @Test(arguments: [
    ("see https://example.com/foo(bar).", ["https://example.com/foo(bar)"]),
    ("(https://example.com)", ["https://example.com"]),
    ("**https://example.com**", ["https://example.com"]),
    ("[docs](https://example.com/a?b=1#c) more", ["https://example.com/a?b=1#c"]),
    ("on http://[::1]:3000/", ["http://[::1]:3000/"]),
    ("https://example.com/a。次", ["https://example.com/a"]),
  ]) func urls(line: String, expected: [String]) {
    #expect(texts(line) == expected)
    #expect(terminalLinks(line).allSatisfy { $0.kind == .url })
  }

  @Test(arguments: [
    ("modified:   src/config/url.zig", ["src/config/url.zig"]),
    ("Edit src/main.ts.", ["src/main.ts"]),
    ("Loading /usr/share/foo...", ["/usr/share/foo"]),
    ("cd ../..", ["../.."]),
    ("cat ~/.config/app `./b.txt`", ["~/.config/app", "./b.txt"]),
    ("(@scope/pkg/src/a.ts, docs/b.md)", ["@scope/pkg/src/a.ts", "docs/b.md"]),
    ("src/app/(home)/[[...slug]]/page.tsx", ["src/app/(home)/[[...slug]]/page.tsx"]),
    ("app/@modal/(.)photo/[id]/page.tsx:3:5", ["app/@modal/(.)photo/[id]/page.tsx:3:5"]),
    ("app/a/b/(..)(..)photo/page.tsx:3:5", ["app/a/b/(..)(..)photo/page.tsx:3:5"]),
    ("(.)[id]/page.tsx:3:5", ["(.)[id]/page.tsx:3:5", "/page.tsx:3:5"]),
    ("routes/$id.tsx", ["routes/$id.tsx"]),
    ("گزارش‌ها/界.md", ["گزارش‌ها/界.md"]),
    (#"C:\repo\a.ts:3"#, [#"C:\repo\a.ts:3"#]),
  ]) func paths(line: String, expected: [String]) {
    #expect(texts(line) == expected)
  }

  @Test(arguments: [
    ("src/a.ts:3:7 - error", "src/a.ts:3:7"),
    ("src/a.ts:12:const x = 1", "src/a.ts:12"),
    ("src/a.ts:const x = 1", "src/a.ts"),
    ("src/a.ts(3,7): error", "src/a.ts:3:7"),
    ("a.ts:3:7: error", "a.ts:3:7"),
    ("a.cs(3,7): error", "a.cs:3:7"),
    ("    at main (/repo/a.js:2:9)", "/repo/a.js:2:9"),
    ("    at file:///repo/a%20b.mjs:2:9", "file:///repo/a%20b.mjs#L2C9"),
    (#"  File "main.py", line 12, in f"#, "main.py:12"),
    ("./run.sh: line 3: foo", "./run.sh:3"),
    ("run.sh: line 3: foo", "run.sh:3"),
    ("in /srv/index.php on line 4", "/srv/index.php:4"),
  ]) func positions(line: String, expected: String) {
    #expect(texts(line) == [expected])
  }

  @Test(arguments: [
    ("open 'my dir/a.txt'", ["my dir/a.txt", "dir/a.txt"]),
    ("/My App/src/a.test.ts:3 bad", ["/My App/src/a.test.ts:3", "/My", "App/src/a.test.ts:3"]),
    (#"C:\My App\a.ts:3 bad"#, [#"C:\My App\a.ts:3"#, #"C:\My"#, #"App\a.ts:3"#]),
    ("cp /bin/foo src/b.ts", ["/bin/foo src/b.ts", "/bin/foo", "src/b.ts"]),
  ]) func spaced(line: String, expected: [String]) {
    #expect(texts(line) == expected)
  }

  @Test(arguments: ["// a comment", "s3://bucket/key.txt", "Node.js is fast", "at 12:30:45", "README"])
  func nothing(line: String) {
    #expect(texts(line).isEmpty)
  }

  @Test func targets() {
    #expect(fileTarget("src/main.ts:42:7", cwd: "/repo")?.text == "/repo/src/main.ts:42:7")
    #expect(fileTarget("./a.ts", cwd: "/repo/")?.path == "/repo/a.ts")
    #expect(fileTarget("~/notes.md:3", cwd: "/Users/sam/repo")?.text == "/Users/sam/notes.md:3")
    #expect(fileTarget("/etc/hosts", cwd: "/repo")?.path == "/etc/hosts")
    #expect(fileTarget("src/a.ts:42-64", cwd: "/repo")?.line == 42)
    #expect(fileTarget(#"src\a.ts"#, cwd: #"C:\repo"#)?.path == #"C:\repo\src\a.ts"#)
    #expect(fileTarget("file:///repo/a%20b.mjs#L2C9", cwd: "/x")?.text == "/repo/a b.mjs:2:9")
    #expect(fileTarget("file://elsewhere/share/a", cwd: "/x") == nil)
  }

  @Test func wrappedCells() {
    let line = WrappedLine(rows: [Array("see https").map(String.init), Array("://a.io x").map(String.init)])
    #expect(line.text == "see https://a.io x")
    let link = terminalLinks(line.text)[0]
    #expect(line.offset(row: 1, column: 3) == 12)
    let cells = line.cells(link.start, link.end)
    #expect(cells.map(\.row) == [0, 1])
    #expect(cells.map(\.columns) == [4..<9, 0..<7])
    // A wide character takes two cells and one place in the text.
    let wide = WrappedLine(rows: [["界", "", " ", "a", "/", "b"]])
    #expect(wide.offset(row: 0, column: 3) == 2)
    #expect(wide.cells(2, 5).first?.columns == 3..<6)
  }
}
