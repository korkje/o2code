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
    first.draft = "half a thought"
    first.contexts = [DraftContext.thread("a", title: "Other", environment: "env")]
    draft.offsets = [first.contexts[0].id: 4]
    draft.save(first, immediate: true)

    let second = model()
    let again = Draft(key: second.composerKey)
    again.appear(second)
    #expect(second.draft == "half a thought")
    #expect(second.contexts.map(\.label) == ["Other"])
    #expect(again.offsets[second.contexts[0].id] == 4)
    again.clear(second)

    let third = model()
    Draft(key: third.composerKey).appear(third)
    #expect(third.draft.isEmpty && third.contexts.isEmpty)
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
