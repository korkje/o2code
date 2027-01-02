import AppKit
import O2Core
import SwiftUI
import T3Kit

extension NSAttributedString.Key {
  /// On a code block: its text, for the copy button. On a table: a `CopiedTable`.
  nonisolated static let codeToCopy = NSAttributedString.Key("o2.codeToCopy")
  /// The language a code block says it is in.
  nonisolated static let codeLanguage = NSAttributedString.Key("o2.codeLanguage")
  /// On room kept for a view: the view's id.
  nonisolated static let inlineView = NSAttributedString.Key("o2.inlineView")
}

/// Holds the text, which has a view just as wide as itself. Moving that view sideways moves what is
/// drawn already, where moving the text inside a wide view would draw it all again.
final class Paper: NSView {
  private let text: TranscriptTextView

  init(_ text: TranscriptTextView) {
    self.text = text
    super.init(frame: .zero)
    autoresizingMask = .width
    addSubview(text)
  }

  required init?(coder: NSCoder) { fatalError("not archived") }

  override var isFlipped: Bool { true }

  /// A click beside the column belongs to the text too: it ends a selection, or starts one at the line.
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) === self ? text : super.hitTest(point) }
}

/// A text with its layout, which can be made away from the main thread as long as no view has it.
nonisolated final class Typeset: @unchecked Sendable {
  let storage = NSTextStorage()
  let layout = ChipLayoutManager()
  let container: NSTextContainer

  init(width: Double) {
    container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
  }

  /// Nobody else may touch it until this is done.
  @concurrent func lay() async {
    storage.addLayoutManager(layout)
    layout.ensureLayout(for: container)
  }
}

final class TranscriptTextView: NSTextView {
  /// Room beside the column, for chips and selections that reach a little over the edge.
  private static let edge = 8.0
  /// Tells which message a character belongs to.
  var owner: (Int) -> String? = { _ in nil }
  /// Makes a quote of a selection, and puts it in the message or in a side chat.
  var quote: (NSRange) -> Quote? = { _ in nil }
  var act: (Quote, _ aside: Bool) -> Void = { _, _ in }
  var canAskAside: () -> Bool = { false }
  /// Reads aloud from a place on.
  var canRead: () -> Bool = { false }
  var read: (NSRange) -> Void = { _ in }
  /// What a click with the right button offers for a link to a file.
  var itemsForLink: (URL) -> [NSMenuItem] = { _ in [] }
  private var pointedAt: String?
  private var code: (range: NSRange, text: NSObject)?

  private lazy var copyButton: NSButton = {
    let button = NSButton(title: "", target: self, action: #selector(copyCode))
    button.isBordered = false
    button.imagePosition = .imageTrailing
    button.font = .systemFont(ofSize: 11)
    button.toolTip = "Copy code"
    button.isHidden = true
    button.frame.size = NSSize(width: 26, height: 24)
    addSubview(button)
    return button
  }()

  static func make() -> TranscriptTextView {
    let text = Typeset(width: 400)
    text.storage.addLayoutManager(text.layout)
    let view = TranscriptTextView(frame: .zero, textContainer: text.container)
    view.typeset = text
    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.textContainerInset = NSSize(width: 0, height: 16)
    view.autoresizingMask = []
    view.isVerticallyResizable = false
    // Links keep the colours they are drawn with.
    view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
    view.setAccessibilityLabel("Transcript")
    return view
  }

  /// Views don't keep their storage alive when the text system was put together by hand.
  private var typeset: Typeset?

  /// Shows another text, laid out already.
  func adopt(_ text: Typeset) {
    text.layout.pointedAt = pointedAt
    // `replaceTextContainer` would move the new container to the old layout.
    textContainer?.textView = nil
    text.container.textView = self
    typeset = text
    needsDisplay = true
  }

  /// The panel on the right is see-through, which would change the colours of the fills.
  override var allowsVibrancy: Bool { false }

  func place(column: Double, x: Double) {
    let origin = NSPoint(x: (x - Self.edge).rounded(), y: 0)
    if frame.origin != origin { setFrameOrigin(origin) }
    if textContainer?.size.width != CGFloat(column) {
      textContainer?.size.width = column
      fit()
    }
  }

  override var textContainerOrigin: NSPoint { NSPoint(x: Self.edge, y: textContainerInset.height) }

  /// Makes the view exactly as tall as its text.
  func fit() {
    guard let layoutManager, let textContainer else { return }
    layoutManager.ensureLayout(for: textContainer)
    let height = ceil(layoutManager.usedRect(for: textContainer).height + 2 * textContainerInset.height)
    let size = NSSize(width: textContainer.size.width + 2 * Self.edge, height: height)
    if frame.size != size { setFrameSize(size) }
    if let page = superview, page.frame.height != height { page.setFrameSize(NSSize(width: page.superview?.bounds.width ?? page.frame.width, height: height)) }
    hideCopyButton()
  }

  private var inline: [String: NSView] = [:]

  /// Lays the views over the room the text keeps for them. Those that have none any more go away.
  func place(_ items: [String: InlineItem]) {
    guard let textStorage, let layoutManager, let textContainer else { return }
    var frames: [String: NSRect] = [:]
    textStorage.enumerateAttribute(.inlineView, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
      guard let id = value as? String else { return }
      let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1), actualCharacterRange: nil)
      let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
      frames[id] = NSRect(x: textContainerOrigin.x, y: textContainerOrigin.y + rect.minY, width: textContainer.size.width, height: items[id]?.height ?? 0)
    }
    for (id, view) in inline where frames[id] == nil || items[id] == nil {
      view.removeFromSuperview()
      inline[id] = nil
    }
    for (id, frame) in frames {
      guard let item = items[id] else { continue }
      let view = inline[id] ?? {
        let view = NSHostingView(rootView: item.view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        view.sizingOptions = []
        view.setAccessibilityLabel(item.name)
        addSubview(view)
        return view
      }()
      inline[id] = view
      if view.frame != frame { view.frame = frame }
    }
  }

  func top(ofCharacter index: Int) -> Double {
    guard let layoutManager, index < layoutManager.numberOfGlyphs else { return 0 }
    return layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: index), effectiveRange: nil).minY + textContainerInset.height
  }

  var firstVisibleCharacter: Int {
    guard let layoutManager, let textContainer, let scroll = enclosingScrollView else { return 0 }
    let top = scroll.contentView.bounds.minY + scroll.contentInsets.top - textContainerInset.height
    return layoutManager.characterIndexForGlyph(at: layoutManager.glyphIndex(for: NSPoint(x: 0, y: top), in: textContainer))
  }

  /// Copies text only: the reading colours and sizes would look wrong anywhere else.
  override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

  /// The system's own only knows this type by its old name, and would copy nothing.
  override func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
    guard let textStorage else { return false }
    let parts = selectedRanges.map(\.rangeValue).filter { $0.length > 0 }.map { (textStorage.string as NSString).substring(with: $0) }
    let text = CopiedText.plain(parts.joined(separator: "\n"))
    guard !text.isEmpty else { return false }
    board.clearContents()
    return board.setString(text, forType: .string)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = event.type == .rightMouseDown || event.type == .leftMouseDown ? super.menu(for: event) : NSMenu()
    guard let menu else { return nil }
    if let more = linkMenu(event), !more.isEmpty {
      // The system's own two open and copy the bare link, which for a file says nothing.
      menu.items.filter { ["_openLinkFromMenu:", "_copyLinkFromMenu:", "openLinkFromMenu:", "copyLinkFromMenu:"].contains($0.action.map(NSStringFromSelector) ?? "") }.forEach(menu.removeItem)
      if menu.items.first?.isSeparatorItem == false { menu.insertItem(.separator(), at: 0) }
      for item in more.reversed() { menu.insertItem(item, at: 0) }
    }
    guard quote(selectedRange()) != nil else { return menu }
    menu.insertItem(.separator(), at: 0)
    if canRead() { menu.insertItem(item("Read from Here", #selector(readFromHere), "speaker.wave.2"), at: 0) }
    if canAskAside() { menu.insertItem(item("Ask in Side Chat", #selector(askAside), "plus.bubble"), at: 0) }
    menu.insertItem(item("Quote in Message", #selector(quoteSelection), "text.quote"), at: 0)
    return menu
  }

  private func linkMenu(_ event: NSEvent) -> [NSMenuItem]? {
    guard [.rightMouseDown, .leftMouseDown].contains(event.type), let textStorage, let layoutManager, let textContainer, textStorage.length > 0 else { return nil }
    let point = convert(event.locationInWindow, from: nil)
    let index = layoutManager.characterIndex(
      for: NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y), in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
    guard index < textStorage.length, let url = textStorage.attribute(.link, at: index, effectiveRange: nil) as? URL else { return nil }
    return itemsForLink(url)
  }

  private func item(_ title: String, _ action: Selector, _ symbol: String) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = self
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    return item
  }

  @objc private func quoteSelection() { if let quote = quote(selectedRange()) { act(quote, false) } }
  @objc private func readFromHere() { read(selectedRange()) }
  @objc private func askAside() { if let quote = quote(selectedRange()) { act(quote, true) } }

  /// Marks the words that are being read aloud.
  func mark(spoken range: NSRange?) {
    guard let layoutManager, let textStorage, range != spoken else { return }
    if let spoken, NSMaxRange(spoken) <= textStorage.length { layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: spoken) }
    spoken = range
    if let range { layoutManager.addTemporaryAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.22), forCharacterRange: range) }
  }
  private var spoken: NSRange?

  // MARK: Pointer

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for area in trackingAreas where area.owner === self && area.userInfo?["o2"] != nil { removeTrackingArea(area) }
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: ["o2": true]))
  }

  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    point(at: convert(event.locationInWindow, from: nil))
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    point(at: nil)
  }

  func point(at point: NSPoint?) {
    var owner: String?
    var code: (NSRange, NSObject)?
    if let point, let layoutManager, let textContainer, let textStorage, textStorage.length > 0 {
      let place = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
      let index = layoutManager.characterIndexForGlyph(at: layoutManager.glyphIndex(for: place, in: textContainer))
      if index < textStorage.length {
        owner = self.owner(index)
        var range = NSRange()
        if let text = textStorage.attribute(.codeToCopy, at: index, longestEffectiveRange: &range, in: NSRange(location: 0, length: textStorage.length)) as? NSObject {
          // The same code twice in a row is still two blocks.
          let style = textStorage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
          if text is String, let block = style?.textBlocks.last { range = NSIntersectionRange(range, textStorage.range(of: block, at: index)) }
          code = (range, text)
        }
      }
    }
    if owner != pointedAt {
      let changed = [pointedAt, owner].compactMap(\.self)
      pointedAt = owner
      (layoutManager as? ChipLayoutManager)?.pointedAt = owner
      // Only the small lines that come and go, not the whole text.
      if let textStorage {
        textStorage.enumerateAttribute(.shownWithPointerOn, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
          if let value = value as? String, changed.contains(value) { layoutManager?.invalidateDisplay(forCharacterRange: range) }
        }
      }
    }
    guard code?.0 != self.code?.range else { return }
    hideCopyButton()
    guard let code, let layoutManager, let textContainer else { return }
    self.code = code
    let rect = layoutManager.boundingRect(forGlyphRange: layoutManager.glyphRange(forCharacterRange: code.0, actualCharacterRange: nil), in: textContainer)
    let language = textStorage?.attribute(.codeLanguage, at: code.0.location, effectiveRange: nil) as? String ?? ""
    copyButton.attributedTitle = NSAttributedString(string: language, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
    copyButton.imagePosition = language.isEmpty ? .imageOnly : .imageTrailing
    show("doc.on.doc")
    copyButton.frame.size = NSSize(width: language.isEmpty ? 26 : copyButton.fittingSize.width + 12, height: 24)
    copyButton.toolTip = code.1 is CopiedTable ? "Copy table" : "Copy code"
    copyButton.setFrameOrigin(NSPoint(x: textContainerOrigin.x + textContainer.size.width - copyButton.frame.width - 6, y: textContainerOrigin.y + rect.minY - 5))
    copyButton.isHidden = false
  }

  private func hideCopyButton() {
    code = nil
    copyButton.isHidden = true
  }

  private func show(_ symbol: String) {
    copyButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Copy code")?.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
    copyButton.contentTintColor = .secondaryLabelColor
  }

  @objc private func copyCode() {
    guard let code else { return }
    if let table = code.text as? CopiedTable {
      table.write(to: .general)
    } else if let text = code.text as? String {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    }
    show("checkmark")
  }

  /// Goes over the first block of code and tells where its button shows, from top to bottom and left to right.
  func studioCode() {
    guard let textStorage, let layoutManager, let textContainer else { return }
    textStorage.enumerateAttribute(.codeToCopy, in: NSRange(location: 0, length: textStorage.length)) { value, range, stop in
      guard value is String else { return }
      stop.pointee = true
      let rect = layoutManager.boundingRect(forGlyphRange: layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: textContainer)
      for y in stride(from: rect.minY - 6, through: rect.maxY + 6, by: 4) {
        let shown = stride(from: 4.0, to: textContainer.size.width, by: 20).map { x in
          point(at: NSPoint(x: x + textContainerOrigin.x, y: y + textContainerOrigin.y))
          return copyButton.isHidden ? "." : "#"
        }
        print(Int(y - rect.minY), shown.joined())
      }
      point(at: nil)
    }
  }

  /// Selects in the first block of code, all of it, before it, and across both.
  func studioSelect(_ name: String) {
    guard let textStorage else { return }
    window?.makeFirstResponder(self)
    textStorage.enumerateAttribute(.codeToCopy, in: NSRange(location: 0, length: textStorage.length)) { value, range, stop in
      guard value is String else { return }
      stop.pointee = true
      let before = NSRange(location: max(0, range.location - 20), length: min(20, range.location))
      setSelectedRange(["part": NSRange(location: range.location, length: min(12, range.length)), "code": range, "before": before][name] ?? NSUnionRange(before, range))
    }
  }

  func studio(_ step: String) { (delegate as? TranscriptView.Coordinator)?.studio(step) }
}
