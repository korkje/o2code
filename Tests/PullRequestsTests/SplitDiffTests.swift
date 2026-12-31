import AppKit
import O2Core
import SwiftUI
import Testing
@testable import PullRequests

@Suite struct SplitDiffTests {
  private func file(_ hunks: String) throws -> Patch {
    try #require(Patch.parse("diff --git a/a.swift b/a.swift\n--- a/a.swift\n+++ b/a.swift\n" + hunks).first)
  }

  @Test func changesStandBesideWhatTheyReplaced() throws {
    let file = try file("@@ -1,4 +1,4 @@\n one\n-two\n-three\n+2\n four\n+five")
    #expect(file.pairs() == [
      Pair(old: 0, new: 0), Pair(old: 1, new: 1), Pair(old: 2, new: 4), Pair(old: 3, new: nil), Pair(old: 5, new: 5), Pair(old: nil, new: 6),
    ])
  }

  @Test func aMissingNewlineDoesNotPartTheHalvesOfAChange() throws {
    let file = try file("@@ -1 +1 @@\n-a\n\\ No newline at end of file\n+b\n\\ No newline at end of file")
    #expect(file.pairs() == [Pair(old: 0, new: 0), Pair(old: 1, new: 3), Pair(old: 2, new: 2), Pair(old: 4, new: 4)])
  }

  @Test func eachSideHasItsOwnNumbersAndAsManyRows() throws {
    let file = try file("@@ -7,2 +9,3 @@\n let a\n-var b\n+let b\n+let c")
    let rows = file.pairs()
    let panes = [true, false].map { old in
      let column = Column(old: old, lines: rows.map { old ? $0.old : $0.new })
      return PatchText.render(file, column: column, marked: [], slots: [2], colors: file.colors())
    }
    let texts = panes.map { pane in
      let string = pane.0.string as NSString
      return pane.1.map { string.substring(with: string.lineRange(for: NSRange(location: $0, length: 0))) }
    }
    #expect(texts[0] == ["@@ -7,2 +9,3 @@\n", "   7   let a\n", "   8  -var b\n", "\n"])
    #expect(texts[1] == ["@@ -7,2 +9,3 @@\n", "   9   let a\n", "  10  +let b\n", "  11  +let c\n"])
    // The row with a view has room on both sides, and the gap across from a lone line is not copied.
    #expect(panes[0].0.string.split(separator: "\n", omittingEmptySubsequences: false).count
      == panes[1].0.string.split(separator: "\n", omittingEmptySubsequences: false).count)
    #expect(panes[0].0.attribute(.cardRow, at: panes[0].1[3], effectiveRange: nil) as? Int == -1)
    // Colours follow the line onto the new side.
    let found = (panes[1].0.string as NSString).range(of: "let c")
    #expect(panes[1].0.attribute(.foregroundColor, at: found.location, effectiveRange: nil) as? NSColor == PatchText.ink(.keyword))
  }
}

/// The panes themselves, in no window.
@MainActor @Suite struct DiffPanesTests {
  private func panes() -> DiffPanes {
    let panes = DiffPanes(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
    #expect(panes.arrange(split: true))
    let text = (1...40).map { "line \($0) " + String(repeating: "x", count: 100) }.joined(separator: "\n")
    for view in panes.texts {
      view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)]))
      view.layoutManager?.ensureLayout(for: view.textContainer!)
      view.sizeToFit()
    }
    return panes
  }

  @Test func theSidesScrollTogether() {
    let panes = panes()
    #expect(!panes.arrange(split: true))
    let (left, right) = (panes.scrolls[0].contentView, panes.scrolls[1].contentView)
    left.scroll(to: NSPoint(x: 90, y: 150))
    #expect(right.bounds.origin == NSPoint(x: 90, y: 150))
    right.scroll(to: NSPoint(x: 0, y: 30))
    #expect(left.bounds.origin == NSPoint(x: 0, y: 30))
  }

  @Test func aSelectionPicksTheLinesOfItsSide() {
    let panes = panes()
    let (left, right) = (panes.texts[0], panes.texts[1])
    // Three rows: one unchanged, one replaced, one only added.
    (left.lines, right.lines) = ([0, 1, nil], [0, 2, 3])
    (left.starts, right.starts) = ([0, 10, 20], [0, 10, 20])
    var picked: ClosedRange<Int>?
    let coordinator = PatchText.Coordinator()
    coordinator.selection = Binding { picked } set: { picked = $0 }
    (left.delegate, right.delegate) = (coordinator, coordinator)
    right.setSelectedRange(NSRange(location: 10, length: 15))
    #expect(picked == 2...3)
    left.setSelectedRange(NSRange(location: 12, length: 0))
    #expect(picked == 1...1)
    #expect(right.selectedRange().length == 0)
  }

  @Test func oneViewWraps() {
    let panes = DiffPanes(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
    #expect(panes.arrange(split: false))
    #expect(panes.texts.count == 1 && panes.texts[0].twin == nil)
    #expect(panes.texts[0].frame.width == panes.scrolls[0].contentSize.width)
  }
}
