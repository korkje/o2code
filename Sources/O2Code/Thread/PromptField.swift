import AppKit
import SwiftUI

/// The message box. Return sends, Shift-Return and Option-Return start a new line.
///
/// `TextField` cannot tell those apart while an input method is composing, so this is a text view.
struct PromptField: NSViewRepresentable {
  @Binding var text: String
  let prompt: String
  let onSend: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let field = PromptTextView(usingTextLayoutManager: false)
    field.delegate = context.coordinator
    field.font = .preferredFont(forTextStyle: .body)
    field.drawsBackground = false
    field.isRichText = false
    field.allowsUndo = true
    field.isAutomaticQuoteSubstitutionEnabled = false
    field.isAutomaticDashSubstitutionEnabled = false
    field.textContainerInset = .zero
    field.textContainer?.lineFragmentPadding = 0
    field.isVerticallyResizable = true
    field.autoresizingMask = .width
    field.setAccessibilityLabel("Message")
    let scroll = NSScrollView()
    scroll.documentView = field
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.parent = self
    guard let field = scroll.documentView as? PromptTextView else { return }
    if field.string != text { field.string = text }
    field.prompt = prompt
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
    let font = NSFont.preferredFont(forTextStyle: .body)
    let line = ceil(font.ascender - font.descender + font.leading)
    // A trailing newline needs a line of its own, which measuring only gives with a character on it.
    let size = ((text + " ") as NSString).boundingRect(
      with: NSSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: [.font: font])
    return CGSize(width: width, height: min(max(ceil(size.height), line * 2), line * 12))
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: PromptField
    init(_ parent: PromptField) { self.parent = parent }

    func textDidChange(_ notification: Notification) {
      if let field = notification.object as? NSTextView { parent.text = field.string }
    }

    func textView(_ field: NSTextView, doCommandBy command: Selector) -> Bool {
      guard command == #selector(NSResponder.insertNewline) else { return false }
      if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }
      parent.onSend()
      return true
    }
  }
}

final class PromptTextView: NSTextView {
  var prompt = "" { didSet { if prompt != oldValue { needsDisplay = true } } }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // Typing works at once when a thread opens, as in T3 Code.
    if let window { Task { window.makeFirstResponder(self) } }
  }

  override func draw(_ dirty: NSRect) {
    super.draw(dirty)
    guard string.isEmpty, !hasMarkedText() else { return }
    prompt.draw(at: textContainerOrigin, withAttributes: [.font: font as Any, .foregroundColor: NSColor.placeholderTextColor])
  }

  override func didChangeText() {
    super.didChangeText()
    needsDisplay = true
  }
}
