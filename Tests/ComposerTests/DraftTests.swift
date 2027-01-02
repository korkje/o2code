import Foundation
import O2Core
import T3Kit
import Testing

@testable import Composer

/// What outlasts the window. These write to the test runner's own settings and take it out again.
private func model() -> AppModel { AppModel(store: .init(url: URL(filePath: "/tmp/o2code-tests-no-session.json"))) }

@Suite(.serialized) struct DraftTests {
  @Test func aDraftIsThereAfterARelaunch() {
    let first = model()
    let draft = Draft(key: first.composerKey)
    let other = DraftContext.thread("a", title: "Other", environment: "env")
    first.draft = "half a thought"
    first.contexts = [other]
    draft.cursor = 4
    draft.anchor(first)
    draft.save(first, immediate: true)

    let second = model()
    let again = Draft(key: second.composerKey)
    again.appear(second)
    #expect(second.draft == "half \(other.reference) a thought")
    #expect(second.contexts.map(\.label) == ["Other"])
    again.clear(second)

    let third = model()
    Draft(key: third.composerKey).appear(third)
    #expect(third.draft.isEmpty && third.contexts.isEmpty)
  }

  @Test func whatIsDeletedFromTheTextIsNoLongerAttachedUntilUndo() {
    let model = model()
    let draft = Draft(key: model.composerKey)
    defer { draft.clear(model) }
    let other = DraftContext.thread("a", title: "Other", environment: "env")
    let picture = DraftContext(id: "p", kind: "image", label: "image.png")
    model.contexts = [other, picture]
    draft.anchor(model)
    #expect(model.draft == other.reference + " ")
    draft.follow("", model)
    #expect(model.contexts.map(\.id) == ["p"])
    draft.follow(other.reference, model)
    #expect(model.contexts.map(\.id) == ["p", other.id])
    // Taken away somewhere else, as a comment beside the code is.
    model.draft = "See \(other.reference) first"
    model.contexts = [picture]
    draft.anchor(model)
    #expect(model.draft == "See first")
  }

  @Test func pastedNamesOfUnknownThingsAreWords() {
    let model = model()
    let draft = Draft(key: model.composerKey)
    let (here, there) = (DraftContext.thread("a", title: "Here", environment: "e"), DraftContext.thread("b", title: "There", environment: "e"))
    model.contexts = [here]
    defer { model.contexts = [] }
    #expect(draft.adopted("\(here.reference) and \(there.reference)", model) == "\(here.reference) and There")
  }

  @Test func stashPutsAwayAndBringsBack() {
    let model = model()
    let draft = Draft(key: model.composerKey)
    while !draft.stashes.isEmpty { draft.discardStash(0) }
    model.draft = "for later"
    draft.stash(model)
    #expect(model.draft.isEmpty)
    #expect(draft.stashes.count == 1)
    draft.stash(model)
    #expect(model.draft == "for later")
    #expect(draft.stashes.isEmpty)
    draft.clear(model)
  }

  @Test func arrowsLeaveAQueuedEditAndANewThreadAlone() {
    let model = model()
    #expect(!Draft(key: model.composerKey).history(older: true, model))
  }
}
