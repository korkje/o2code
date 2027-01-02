import AppKit
import O2Core
import SwiftUI
import Testing

@testable import Composer

@MainActor @Suite(.serialized) struct UndoTests {
  /// The whole box, as in the app, in a window that is never shown.
  @Test func undoBringsBackWhatWasNamedInTheText() async throws {
    let model = AppModel(store: .init(url: URL(filePath: "/tmp/o2code-tests-no-session.json")))
    let host = NSHostingView(rootView: ComposerView(isRunning: false).environment(model))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: .borderless, backing: .buffered, defer: true)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))
    let field = try #require(host.first(PromptTextView.self))
    let undo = try #require(field.undoManager)
    // No events come here, which would end the steps.
    undo.groupsByEvent = false
    func step(_ change: () -> Void) async throws {
      undo.beginUndoGrouping()
      change()
      undo.endUndoGrouping()
      try await Task.sleep(for: .milliseconds(100))
    }
    let other = DraftContext.thread("a", title: "Other", environment: "env")
    try await step { field.insertText("see ", replacementRange: field.selectedRange()) }
    undo.beginUndoGrouping()
    model.attach(other)
    try await Task.sleep(for: .milliseconds(200))
    undo.endUndoGrouping()
    #expect(model.draft == "see \(other.reference) ")
    #expect(Links.shown(model.draft).hasSuffix("Other "))

    // The space, and then the whole name at once.
    try await step { field.deleteBackward(nil) }
    try await step { field.deleteBackward(nil) }
    #expect(model.draft == "see ")
    #expect(model.contexts.isEmpty)
    undo.undo()
    try await Task.sleep(for: .milliseconds(200))
    #expect(model.draft.contains(other.reference))
    #expect(model.contexts.map(\.id) == [other.id])
    Draft.current(model).clear(model)
  }
}
