import Foundation
import O2Core
import T3Kit
import Testing

@testable import Composer

/// Cases from T3's composerTrigger.test.ts and composer logic.

@Suite struct MessageTests {
  @Test func fileLinks() {
    #expect(Message.fileLink("docs/My File (draft).md") == "[My File (draft).md](docs/My%20File%20%28draft%29.md)")
    #expect(Message.fileLink("C:\\repo\\src\\index.ts") == "[index.ts](C:%5Crepo%5Csrc%5Cindex.ts)")
    #expect(Message.fileLink("pkg/__init__.py") == "[\\_\\_init\\_\\_.py](pkg/__init__.py)")
  }

  @Test func sideQuestions() {
    #expect(Message.sideQuestion("/side") == "")
    #expect(Message.sideQuestion("  /SIDE  why does this fail?\nline two ") == "why does this fail?\nline two")
    #expect(Message.sideQuestion("/btw /BTW why?") == "why?")
    #expect(Message.sideQuestion("/side /btw returns 404") == "/btw returns 404")
    #expect(Message.sideQuestion("/side\n    if ready:\n        print(\"go\")\n") == "    if ready:\n        print(\"go\")")
    #expect(Message.sideQuestion("/sidebar") == nil)
  }

  @Test func queuesByPreferenceAndCommand() {
    #expect(!Message.queues("fix", hasFiles: false, preference: false, alternate: false))
    #expect(Message.queues("fix", hasFiles: false, preference: false, alternate: true))
    #expect(!Message.queues("fix", hasFiles: false, preference: true, alternate: true))
    #expect(Message.queues("/review", hasFiles: false, preference: false, alternate: false))
    #expect(!Message.queues("/goal done", hasFiles: false, preference: false, alternate: false))
  }

  @Test func contextIds() {
    #expect(Message.contextId("thread_abc-1") == "thread_abc-1")
    let odd = Message.contextId("review-comment_pr-reference:https://example.com/pull/1")
    #expect(odd.hasPrefix("review-comment_pr-reference-https-example-com-pu"))
    #expect(odd.count <= 48 + 17)
    #expect(Message.contextId("::") .hasPrefix("ctx-"))
  }

  @Test func placesReferencesWithSpaces() {
    let thread = DraftContext.thread("a", title: "One", environment: "env")
    let picture = DraftContext(id: "p", kind: "image", label: "image.png")
    let (text, records) = Message.compose("see " + thread.reference + " now", contexts: [picture, thread])
    #expect(text == "see " + thread.reference + " now " + picture.reference)
    #expect(records?["records"]?.array?.map { $0["kind"]?.string } == ["thread", "image"])
    // A picture that was taken away leaves nothing behind.
    #expect(Message.compose("see " + picture.reference + " now", contexts: []).0 == "see now")
  }

  @Test func titlesReadLikeText() {
    let thread = DraftContext.thread("a", title: "Sync fix", environment: "env")
    #expect(Message.title("Check " + thread.reference, images: 0, fileName: nil, labels: []) == "Check Sync fix")
    #expect(Message.title("Open [a.swift](Sources/a.swift)", images: 0, fileName: nil, labels: []) == "Open a.swift")
    #expect(Message.title(Message.attachmentsOnly, images: 2, fileName: "x.png", labels: []) == "Attached images")
    #expect(Message.title(String(repeating: "word ", count: 20), images: 0, fileName: nil, labels: []).hasSuffix("..."))
  }

  @Test func largePastesBecomeFiles() {
    #expect(Message.asFile(String(repeating: "a", count: 32 * 1024), remaining: 120_000))
    #expect(!Message.asFile("a", remaining: 10))
    #expect(Message.asFile("abc", remaining: 2))
  }
}
