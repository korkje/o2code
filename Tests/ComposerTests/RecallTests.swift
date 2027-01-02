import Foundation
import O2Core
import T3Kit
import Testing

@testable import Composer

/// Cases from T3's composerPromptHistory.test.ts.

private func review(_ note: String) -> String {
  "<review_comment sectionId=\"s\" filePath=\"f.ts\" startIndex=\"1\" endIndex=\"1\">\(note)</review_comment>"
}

@Suite struct RecallTests {
  @Test func removesReferences() {
    let sent = "Look at [Terminal](t3-context://v1/terminal/term-1) please\n    indented  code\n![image](t3-context://v1/image/img-1)"
    #expect(Recall.prompt(sent) == "Look at please\n    indented  code")
    #expect(Recall.prompt("![image](t3-context://v1/image/img-1)") == "")
  }

  @Test func keepsTheFirstLinesIndentation() {
    let code = "    if ready:\n        print(\"go\")"
    #expect(Recall.prompt(code) == code)
    #expect(Recall.prompt("Ultrathink:\n" + code) == code)
    #expect(Recall.prompt("![image](t3-context://v1/image/img-1)\n" + code) == code)
  }

  @Test func stripsOldContextBlocksAtTheEnd() {
    let prose = "Handle <review_comment> tags:"
    #expect(Recall.prompt(prose + "\n\n" + review("note")) == prose)
    #expect(Recall.prompt("Fix\n" + review("a") + "\n" + review("\n```diff\n+x\n```\n")) == "Fix")
    let example = "Use <review_comment>example</review_comment>"
    #expect(Recall.prompt(example) == example)
  }

  @Test func leavesLinksInCodeFences() {
    let fenced = "```\n[Terminal](t3-context://v1/terminal/term-1)\n```"
    #expect(Recall.prompt(fenced) == fenced)
  }

  @Test func walksBackAndForward() {
    #expect(Recall.entries(["first", "second", "second", "![image](t3-context://v1/image/a)", "third"]) == ["first", "second", "third"])
    #expect(Recall.step(older: true, count: 3, active: nil, isEmpty: true) == .recall(2))
    #expect(Recall.step(older: true, count: 3, active: 2, isEmpty: false) == .recall(1))
    #expect(Recall.step(older: true, count: 3, active: 0, isEmpty: false) == .stay)
    #expect(Recall.step(older: false, count: 3, active: 1, isEmpty: false) == .recall(2))
    #expect(Recall.step(older: false, count: 3, active: 2, isEmpty: false) == .clear)
    // An edited recall is a draft like any other.
    #expect(Recall.step(older: true, count: 3, active: nil, isEmpty: false) == .stay)
    #expect(Recall.step(older: false, count: 3, active: nil, isEmpty: false) == .stay)
  }

  @Test func restoresChipsFromRecords() {
    let thread = DraftContext.thread("abc", title: "Fix sync", environment: "env")
    let sent = "Compare with " + thread.reference + " please"
    let restored = Recall.restore(sent, records: [thread.record], removingUnknown: true)
    #expect(restored.text == sent)
    #expect(restored.contexts.map(\.label) == ["Fix sync"])
    #expect(!Recall.restore(sent, removingUnknown: true).text.contains("t3-context"))
    #expect(Recall.restore(sent, removingUnknown: false).text == sent)
  }

  @Test func picturesWithoutWordsStandAboveAnEmptyBox() {
    let picture = DraftContext(id: "p", kind: "image", label: "image.png")
    #expect(Recall.restore(picture.reference, records: [picture.record], removingUnknown: true).text == "")
    let named = "Why is " + picture.reference + " blue"
    #expect(Recall.restore(named, records: [picture.record], removingUnknown: true).text == named)
  }

  @Test func restoresQuotesFromTheirLink() throws {
    let quote = try #require(Quote(NSRange(location: 0, length: 9), of: "The queue is kept in order.", environmentId: "e",
      threadId: "t", messageId: "m"))
    let restored = Recall.restore("Why " + quote.markdown + " ?", removingUnknown: true)
    #expect(restored.text == "Why [The queue](\(quote.link)) ?")
    let chip = try #require(restored.contexts.first)
    #expect(chip.kind == "quote")
    #expect(chip.label == "The queue")
    #expect(chip.fields["link"]?.string == quote.markdown)
    let (text, records) = Message.compose(restored.text, contexts: restored.contexts)
    #expect(text == "Why " + quote.markdown + " ?")
    #expect(records == nil)
  }
}
