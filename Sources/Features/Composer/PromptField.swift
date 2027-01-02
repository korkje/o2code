import AppKit
import O2Core
import SwiftUI

/// The message box. Return sends, Shift-Return and Option-Return start a new line.
///
/// `TextField` cannot tell those apart while an input method is composing, so this is a text view.
struct PromptField: NSViewRepresentable {
  @Environment(AppModel.self) var model
  @Binding var text: String
  let prompt: String
  let onSend: () -> Void

  private static var font: NSFont { .systemFont(ofSize: Choices.shared.textSize - 1) }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let field = PromptTextView(usingTextLayoutManager: false)
    field.delegate = context.coordinator
    field.registerForDraggedTypes([.fileURL, .png, .tiff, .string])
    field.layoutManager?.allowsNonContiguousLayout = true
    field.font = Self.font
    field.drawsBackground = false
    field.isRichText = false
    field.allowsUndo = true
    field.layoutManager?.delegate = field.links
    field.textStorage?.delegate = field.links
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
    let draft = Draft.current(model)
    field.model = model
    let changed = field.draft !== draft
    if changed, let old = field.draft {
      // Another thread is in the box now. What is still going on for the one before must not reach the field.
      old.field = nil
      field.inputContext?.discardMarkedText()
      field.dismissed = nil
      field.takeKeyboard()
    }
    field.draft = draft
    draft.field = field
    field.isEditable = !draft.sending
    if changed || !field.hasMarkedText() && context.coordinator.last != text {
      field.dismissMenu()
      context.coordinator.last = text
      field.string = text
      field.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
      // Text that was set from outside makes the ranges of earlier steps wrong.
      context.coordinator.undo.removeAllActions()
      field.links.refresh(field)
      // A message put back from the transcript refers to things this draft does not have yet.
      let known = Set(model.contexts.map(\.key) + draft.files.map(\.id))
      let places = Recall.places(in: text)
      if draft.recalled == nil, text == Message.attachmentsOnly || places.keys.contains(where: { !known.contains($0) }) {
        Task { await draft.absorb(model) }
      } else if model.contexts.contains(where: { !DraftContext.onShelf($0.kind) && places[$0.key] == nil }) {
        Task { draft.anchor(model) }
      }
    }
    field.prompt = prompt
    field.promptKey = prompt == draft.suggestion ? "Tab" : nil
    if field.font != Self.font { field.font = Self.font }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
    let font = Self.font
    let line = ceil(font.ascender - font.descender + font.leading)
    // Links take the room of their names, not of all that is sent.
    let shown = Links.shown(text)
    // A trailing newline needs a line of its own, which measuring only gives with a character on it.
    if shown.utf16.count > 3000 { return CGSize(width: width, height: line * 12) }
    let size = ((shown + " ") as NSString).boundingRect(
      with: NSSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: [.font: font])
    return CGSize(width: width, height: min(max(ceil(size.height), line * 2), line * 12))
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var last = ""
    var parent: PromptField
    let undo = UndoManager()
    init(_ parent: PromptField) { self.parent = parent }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func textView(_ view: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
      (view as? PromptTextView)?.links.adjusted(new, from: old) ?? new
    }

    func textDidChange(_ notification: Notification) {
      guard let field = notification.object as? PromptTextView, let draft = field.draft,
        parent.model.composerKey == draft.key else { return }
      // The text view's string is bridged, and comparing that in a long draft makes typing lag.
      last = field.string
      last.makeContiguousUTF8()
      parent.text = last
      draft.cursor = field.selectedRange().location
      draft.follow(last, parent.model)
      draft.save(parent.model)
      field.links.refresh(field)
      field.updateMenu()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let field = notification.object as? PromptTextView else { return }
      field.draft?.cursor = field.selectedRange().location
      if field.suggestions.trigger != nil { field.updateMenu() }
    }

    func textView(_ field: NSTextView, doCommandBy command: Selector) -> Bool {
      guard command == #selector(NSResponder.insertNewline) else { return false }
      if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { return false }
      if Choices.shared.sendNeedsCommand(field.string), let editor = field as? PromptTextView, !editor.popover.isShown {
        editor.addLine()
        return true
      }
      if field.hasMarkedText() { return false }
      if let editor = field as? PromptTextView, editor.popover.isShown && !editor.suggestions.items.isEmpty {
        editor.choose(editor.suggestions.selected)
      } else { parent.onSend() }
      return true
    }
  }
}

final class PromptTextView: NSTextView {
  weak var model: AppModel?
  weak var draft: Draft?
  let suggestions = Suggestions()
  let popover = NSPopover()
  var search: Task<Void, Never>?
  let links = Links()
  /// Where the trigger began whose menu was closed with Esc.
  var dismissed: Int?

  private func removeLink(where matches: (NSRange) -> Bool) -> Bool {
    guard isEditable, selectedRange().length == 0, let link = links.all.first(where: { matches($0.range) }) else { return false }
    insertText("", replacementRange: link.range)
    return true
  }

  override func deleteBackward(_ sender: Any?) {
    if !removeLink(where: { NSMaxRange($0) == selectedRange().location }) { super.deleteBackward(sender) }
  }

  override func deleteWordBackward(_ sender: Any?) {
    if !removeLink(where: { NSMaxRange($0) == selectedRange().location }) { super.deleteWordBackward(sender) }
  }

  override func deleteForward(_ sender: Any?) {
    if !removeLink(where: { $0.location == selectedRange().location }) { super.deleteForward(sender) }
  }

  /// A click on a reference shows what it stands for.
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    guard event.clickCount == 1, event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
      let (link, place) = links.chip(at: point, in: self), let key = link.key, show(key, at: place) else { return super.mouseDown(with: event) }
  }

  func showFirst() -> Bool {
    guard let first = links.all.first(where: { $0.key != nil }), let layout = layoutManager, let container = textContainer else { return false }
    let box = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: first.label, actualCharacterRange: nil), in: container)
      .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    guard let (link, place) = links.chip(at: NSPoint(x: box.midX, y: box.midY), in: self), let key = link.key else { return false }
    return show(key, at: place)
  }

  private func show(_ key: String, at place: NSRect) -> Bool {
    guard let model, let draft else { return false }
    if let file = draft.files.first(where: { $0.id == key }) {
      guard let source = file.source else { return false }
      draft.preview = source
      return true
    }
    guard let context = model.contexts.first(where: { $0.key == key }) else { return false }
    let card = NSPopover()
    card.behavior = .transient
    card.contentViewController = NSHostingController(rootView: ContextCard(item: context) { [weak card] in card?.close() }.environment(model))
    card.show(relativeTo: place, of: self, preferredEdge: .minY)
    return true
  }

  /// Where Paste takes from. A test has its own.
  var board = NSPasteboard.general

  override func paste(_ sender: Any?) {
    if !attach(board) { super.paste(sender) }
  }

  /// A field for plain text offers Paste only for text, and ⌘V does nothing while the menu item is off.
  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(paste(_:)), isEditable, canAttach(board) { return true }
    return super.validateUserInterfaceItem(item)
  }

  func canAttach(_ board: NSPasteboard) -> Bool { board.availableType(from: [.fileURL, .png, .tiff]) != nil }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    if canAttach(sender.draggingPasteboard) { return .copy }
    return super.draggingEntered(sender)
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    if canAttach(sender.draggingPasteboard) { return .copy }
    return super.draggingUpdated(sender)
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    if sender.draggingSource as? NSTextView !== self, attach(sender.draggingPasteboard) { return true }
    return super.performDragOperation(sender)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if window?.firstResponder === self && handle(event) { return true }
    return super.performKeyEquivalent(with: event)
  }

  override func keyDown(with event: NSEvent) {
    if !handle(event) { super.keyDown(with: event) }
  }

  var prompt = "" { didSet { if prompt != oldValue { needsDisplay = true } } }

  /// The key that takes the words in the empty box.
  var promptKey: String? { didSet { if promptKey != oldValue { needsDisplay = true } } }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { dismissMenu() }
    // Typing works at once when a thread opens, as in T3 Code.
    takeKeyboard()
  }

  func takeKeyboard() { if window != nil { Task { window?.makeFirstResponder(self) } } }

  override func draw(_ dirty: NSRect) {
    links.drawChips(in: self)
    super.draw(dirty)
    links.drawIcons(in: self)
    guard string.isEmpty, !hasMarkedText() else { return }
    prompt.draw(at: textContainerOrigin, withAttributes: [.font: font as Any, .foregroundColor: NSColor.placeholderTextColor])
    if let promptKey { drawKey(promptKey, after: prompt) }
  }

  private func drawKey(_ key: String, after words: String) {
    guard let font else { return }
    let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: font.pointSize - 3), .foregroundColor: NSColor.secondaryLabelColor]
    let (size, width) = (key.size(withAttributes: small), words.size(withAttributes: [.font: font]).width)
    let line = ceil(font.ascender - font.descender + font.leading)
    // Longer words run on to the end of the line, or past it.
    guard width + size.width + 20 < bounds.width else { return }
    let box = NSRect(x: textContainerOrigin.x + width + 8, y: textContainerOrigin.y + (line - size.height - 2) / 2, width: size.width + 10, height: size.height + 2)
    NSColor.placeholderTextColor.setStroke()
    NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4).stroke()
    key.draw(at: NSPoint(x: box.minX + 5, y: box.minY + 1), withAttributes: small)
  }

  override func didChangeText() {
    super.didChangeText()
    needsDisplay = true
  }
}
