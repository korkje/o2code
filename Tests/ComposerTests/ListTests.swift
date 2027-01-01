import Foundation
import T3Kit
import Testing

@testable import Composer

@Suite struct ListTests {
  private func line(_ text: String) -> String {
    let value = text as NSString
    guard let edit = Lists.newline(value, at: value.length) else { return text + "|none" }
    return value.replacingCharacters(in: edit.range, with: edit.text)
  }

  private func shift(_ text: String, out: Bool) -> String? {
    let value = text as NSString
    return Lists.shift(value, at: value.length, out: out).map { value.replacingCharacters(in: $0.range, with: $0.text) }
  }

  @Test func goesOnWithTheList() {
    #expect(line("- one") == "- one\n- ")
    #expect(line("a\n  * one") == "a\n  * one\n  * ")
    #expect(line("9. nine") == "9. nine\n10. ")
    #expect(line("2) two") == "2) two\n3) ")
    #expect(line("- [x] done") == "- [x] done\n- [ ] ")
    #expect(line("1. [ ] a") == "1. [ ] a\n2. [ ] ")
    #expect(line("> said") == "> said\n> ")
  }

  @Test func endsWithAnEmptyItem() {
    #expect(line("- one\n- ") == "- one\n")
    #expect(line("1. one\n2. ") == "1. one\n")
  }

  @Test func leavesOtherLinesAlone() {
    for text in ["plain", "-no", "1.5 apples", "---", "*stars*", ""] { #expect(line(text) == text + "|none") }
  }

  @Test func movesALevel() {
    #expect(shift("- one", out: false) == "  - one" && shift("  - one", out: true) == "- one")
    #expect(shift("10. ten", out: false) == "    10. ten")
    #expect(shift("- one", out: true) == nil && shift("plain", out: false) == nil && shift("> said", out: false) == nil)
  }

  @Test func sumsUpUnlessToldNotTo() {
    #expect(Draft.sumsUpOnReturn([:], agent: "claude"))
    #expect(!Draft.sumsUpOnReturn(["idleCompaction": "off"], agent: "claude"))
    let own: JSON = ["idleCompaction": "off", "providerInstances": ["claude": ["config": ["idleCompaction": "onReturn"]]]]
    #expect(Draft.sumsUpOnReturn(own, agent: "claude") && !Draft.sumsUpOnReturn(own, agent: "other"))
  }

  @Test func saysWhyThereIsNoSideChat() {
    let row = Menus.slashRows(nil, query: "side", .init(noSide: "Not here")).first { $0.title == "/side" }
    #expect(row?.detail == "Not here")
    if case .unavailable = row?.action {} else { Issue.record("It can be chosen") }
  }
}
