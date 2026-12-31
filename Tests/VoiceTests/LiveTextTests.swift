import Foundation
import Testing

@testable import Voice

/// A draft as the message box holds it while words arrive.
private struct Box {
  var draft: String
  var live: LiveText

  init(_ draft: String = "", selection: NSRange? = nil) {
    self.draft = draft
    live = LiveText(draft: draft, selection: selection ?? NSRange(location: draft.utf16.count, length: 0), language: "en-US")
  }

  mutating func hear(_ words: String, isFinal: Bool = false) {
    if let change = live.hear(words, isFinal: isFinal, in: draft) { draft = LiveText.apply(change, to: draft) }
  }

  mutating func discard() {
    for change in live.discard(in: draft) { draft = LiveText.apply(change, to: draft) }
  }
}

@Suite struct LiveTextTests {
  @Test func guessesReplaceEachOtherUntilFinal() {
    var box = Box("Please")
    box.hear("fix")
    box.hear("fix the tests")
    #expect(box.draft == "Please fix the tests")
    box.hear("Fix the test.", isFinal: true)
    box.hear("Then", isFinal: false)
    #expect(box.draft == "Please Fix the test. Then")
  }

  @Test func typingBeforeAndAfterStaysAndWordsKeepTheirPlace() {
    var box = Box("Hello")
    box.hear("world")
    box.draft = "Oh. Hello world"
    box.live.follow(box.draft)
    box.draft = "Oh. Hello world!"
    box.hear("world again", isFinal: true)
    #expect(box.draft == "Oh. Hello world again!")
  }

  @Test func aChangedGuessBecomesThePersons() {
    var box = Box()
    box.hear("delete the branch")
    box.draft = "delete the tag"
    box.hear("delete the branch now")
    box.hear("Delete the branch now.", isFinal: true)
    #expect(box.draft == "delete the tag")
    box.hear("Please.", isFinal: true)
    #expect(box.draft == "delete the tag Please.")
  }

  @Test func discardTakesOutOnlyWhatWasDictated() {
    var box = Box("Keep this.")
    box.hear("One.", isFinal: true)
    box.hear("Two")
    box.draft = "Keep this. One. Two and typed"
    box.discard()
    #expect(box.draft == "Keep this. and typed")
  }

  @Test func theSelectionIsReplacedAndComesBackOnDiscard() {
    var box = Box("say goodbye now", selection: NSRange(location: 4, length: 7))
    box.hear("hello")
    #expect(box.draft == "say hello now")
    box.discard()
    #expect(box.draft == "say goodbye now")
  }

  @Test func anEmptiedDraftSaysTheMessageWasSent() {
    var box = Box()
    box.hear("ship it", isFinal: true)
    box.draft = ""
    box.hear("and more")
    #expect(box.live.wasCleared)
  }

  @Test func theCleanedTextTakesTheDictatedPlace() {
    var box = Box("Note:")
    box.hear("two hundred files.", isFinal: true)
    box.draft += " Thanks."
    #expect(box.live.dictated(in: box.draft)?.text == " two hundred files.")
    if let change = box.live.replace(with: "200 files.", in: box.draft) { box.draft = LiveText.apply(change, to: box.draft) }
    #expect(box.draft == "Note: 200 files. Thanks.")
  }

  @Test func theCaretStaysWhereThePersonPutIt() {
    let change = LiveText.Change(range: NSRange(location: 6, length: 5), text: "a longer guess")
    #expect(LiveText.selection(NSRange(location: 11, length: 0), after: change).location == 20)
    #expect(LiveText.selection(NSRange(location: 2, length: 0), after: change).location == 2)
    #expect(LiveText.selection(NSRange(location: 15, length: 2), after: change) == NSRange(location: 24, length: 2))
  }
}
