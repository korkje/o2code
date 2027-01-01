import AppKit
import Testing

@testable import Composer

@MainActor struct PasteTests {
  /// ⌘V goes through the menu, which asks the field first.
  @Test(arguments: [NSPasteboard.PasteboardType.png, .tiff, .fileURL, .string]) func pasteIsOnForWhatTheFieldTakes(_ type: NSPasteboard.PasteboardType) {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let field = PromptTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
    field.isRichText = false
    field.board = board
    let item = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    board.declareTypes([type], owner: nil)
    board.setData(Data("file:///tmp/a.png".utf8), forType: type)
    if type != .string { #expect(field.validateUserInterfaceItem(item)) }
    field.isEditable = false
    #expect(!field.validateUserInterfaceItem(item))
  }
}
