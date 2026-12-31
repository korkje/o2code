import AppKit
import O2Core
import T3Kit
import Testing

@testable import Composer

/// The text view on its own, without a window.
private func editor(_ text: String) -> PromptTextView {
  let view = PromptTextView(usingTextLayoutManager: false)
  view.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
  view.layoutManager?.delegate = view.links
  view.textStorage?.delegate = view.links
  view.string = text
  view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
  view.links.refresh(view)
  return view
}

@Suite struct EditorTests {
  @Test func noMenuWhileAnInputMethodComposes() {
    let view = editor("")
    view.setMarkedText("@にほん", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: 0, length: 0))
    #expect(view.hasMarkedText())
    #expect(view.currentTrigger() == nil)
    view.unmarkText()
    #expect(view.currentTrigger()?.query == "にほん")
  }

  @Test func findsOnlyFileMentions() {
    let text = "See " + Message.fileLink("Sources/A b.swift") + " and [docs](https://example.com/a) ![x](x)"
    let found = Links.find(text as NSString)
    #expect(found.map(\.path) == ["Sources/A b.swift"])
  }

  @Test func aMentionIsOneUnitToTheCaretAndDelete() {
    let link = Message.fileLink("Sources/App.swift")
    let view = editor("See " + link)
    let inside = NSRange(location: 8, length: 0)
    #expect(view.links.adjusted(inside, from: NSRange(location: 4, length: 0)).location == view.string.utf16.count)
    #expect(view.links.adjusted(inside, from: NSRange(location: view.string.utf16.count, length: 0)).location == 4)
    view.deleteBackward(nil)
    #expect(view.string == "See ")
  }

  @Test func hidesTheMarkupOfAMention() {
    let view = editor(Message.fileLink("Sources/App.swift"))
    let layout = view.layoutManager!
    layout.ensureLayout(for: view.textContainer!)
    #expect(layout.propertyForGlyph(at: 0) == .null)
    #expect(layout.propertyForGlyph(at: 1) != .null)
  }

  @Test func skillFilesLoseTheirSettings() {
    #expect(PromptTextView.instructions("---\nname: x\n---\n\nDo it.\n") == "Do it.\n")
    #expect(PromptTextView.instructions("Do it.") == "Do it.")
  }
}
