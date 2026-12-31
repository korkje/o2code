import AppKit
import O2Core
import T3Kit

extension NSAttributedString.Key {
  /// On a code block: its text, for the copy button.
  nonisolated static let codeToCopy = NSAttributedString.Key("o2.codeToCopy")
}

final class TranscriptTextView: NSTextView {
  private var originX = 0.0
  /// Tells which message a character belongs to.
  var owner: (Int) -> String? = { _ in nil }
  /// Makes a quote of a selection, and puts it in the message or in a side chat.
  var quote: (NSRange) -> Quote? = { _ in nil }
  var act: (Quote, _ aside: Bool) -> Void = { _, _ in }
  var canAskAside: () -> Bool = { false }
  private var pointedAt: String?
  private var code: (range: NSRange, text: String)?

  private lazy var copyButton: NSButton = {
    let button = NSButton(title: "", target: self, action: #selector(copyCode))
    button.isBordered = false
    button.imagePosition = .imageOnly
    button.toolTip = "Copy code"
    button.isHidden = true
    button.frame.size = NSSize(width: 26, height: 24)
    addSubview(button)
    return button
  }()

  static func make() -> TranscriptTextView {
    let (storage, layout) = (NSTextStorage(), ChipLayoutManager())
    let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    let view = TranscriptTextView(frame: .zero, textContainer: container)
    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.textContainerInset = NSSize(width: 0, height: 16)
    view.autoresizingMask = .width
    view.isVerticallyResizable = false
    // Links keep the colours they are drawn with.
    view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
    view.setAccessibilityLabel("Transcript")
    return view
  }

  /// The panel on the right is see-through, which would change the colours of the fills.
  override var allowsVibrancy: Bool { false }

  func place(column: Double, x: Double) {
    if originX != x {
      originX = x
      invalidateTextContainerOrigin()
      needsDisplay = true
    }
    if textContainer?.size.width != CGFloat(column) {
      textContainer?.size.width = column
      fit()
    }
  }

  override var textContainerOrigin: NSPoint { NSPoint(x: originX, y: textContainerInset.height) }

  /// Makes the view exactly as tall as its text.
  func fit() {
    guard let layoutManager, let textContainer else { return }
    layoutManager.ensureLayout(for: textContainer)
    let height = ceil(layoutManager.usedRect(for: textContainer).height + 2 * textContainerInset.height)
    if frame.height != height { setFrameSize(NSSize(width: superview?.bounds.width ?? frame.width, height: height)) }
    hideCopyButton()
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

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = event.type == .rightMouseDown || event.type == .leftMouseDown ? super.menu(for: event) : NSMenu()
    guard let menu, quote(selectedRange()) != nil else { return menu }
    menu.insertItem(.separator(), at: 0)
    if canAskAside() { menu.insertItem(item("Ask in Side Chat", #selector(askAside), "plus.bubble"), at: 0) }
    menu.insertItem(item("Quote in Message", #selector(quoteSelection), "text.quote"), at: 0)
    return menu
  }

  private func item(_ title: String, _ action: Selector, _ symbol: String) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = self
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    return item
  }

  @objc private func quoteSelection() { if let quote = quote(selectedRange()) { act(quote, false) } }
  @objc private func askAside() { if let quote = quote(selectedRange()) { act(quote, true) } }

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
    var code: (NSRange, String)?
    if let point, let layoutManager, let textContainer, let textStorage, textStorage.length > 0 {
      let place = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
      let index = layoutManager.characterIndexForGlyph(at: layoutManager.glyphIndex(for: place, in: textContainer))
      if index < textStorage.length {
        owner = self.owner(index)
        var range = NSRange()
        if let text = textStorage.attribute(.codeToCopy, at: index, longestEffectiveRange: &range, in: NSRange(location: 0, length: textStorage.length)) as? String { code = (range, text) }
      }
    }
    if owner != pointedAt {
      pointedAt = owner
      (layoutManager as? ChipLayoutManager)?.pointedAt = owner
      needsDisplay = true
    }
    guard code?.0 != self.code?.range else { return }
    hideCopyButton()
    guard let code, let layoutManager, let textContainer else { return }
    self.code = code
    let rect = layoutManager.boundingRect(forGlyphRange: layoutManager.glyphRange(forCharacterRange: code.0, actualCharacterRange: nil), in: textContainer)
    copyButton.setFrameOrigin(NSPoint(x: textContainerOrigin.x + textContainer.size.width - copyButton.frame.width - 6, y: textContainerOrigin.y + rect.minY - 5))
    show("doc.on.doc")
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
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(code.text, forType: .string)
    show("checkmark")
  }

  func studio(_ step: String) { (delegate as? TranscriptView.Coordinator)?.studio(step) }
}
