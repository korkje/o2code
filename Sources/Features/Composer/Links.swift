import AppKit
import O2Core

/// Draws the file mentions, saved secrets and references of the draft as their names. The text stays what is sent.
final class Links: NSObject, NSLayoutManagerDelegate, NSTextStorageDelegate {
  struct Link: Equatable {
    var range: NSRange
    var label: NSRange
    var path: String
    var isSecret = false
    /// The symbol of something attached, and the key of its `DraftContext`.
    var symbol: String?
    var key: String?

    var isChip: Bool { isSecret || symbol != nil }
    /// The character that gives room to a picture: after a secret's name, and before others.
    var icon: Int? { isSecret ? NSMaxRange(label) : symbol == nil ? nil : label.location - 1 }
    /// What shows of it.
    var seen: NSRange { icon.map { NSUnionRange(label, NSRange(location: $0, length: 1)) } ?? label }
  }

  private(set) var all: [Link] = []
  private var drawn: [Link] = []

  private static let pattern = try! NSRegularExpression(
    pattern: #"(?<!!)\[((?:\\.|[^\]\[\\\n])+)\]\(([^()\s]+(?:\([^()\s]*\)[^()\s]*)*)\)"#)

  /// Only links as `Message.fileLink` writes them: the label is the name of what they point to.
  static func find(_ text: NSString) -> [Link] {
    files(text) + secrets(text) + references(text)
  }

  private static func references(_ text: NSString) -> [Link] {
    Recall.marks(in: text).map {
      Link(range: $0.range, label: $0.label, path: text.substring(with: $0.label), symbol: DraftContext.symbol($0.kind), key: $0.key)
    }
  }

  /// The text as it shows, with about the room that the icons take.
  static func shown(_ text: String) -> String {
    let links = find(text as NSString)
    guard !links.isEmpty else { return text }
    let value = NSMutableString(string: text)
    for link in links.sorted(by: { $0.range.location > $1.range.location }) {
      let name = value.substring(with: link.label)
      value.replaceCharacters(in: link.range, with: link.isSecret ? name + "   " : link.symbol == nil ? name : "\u{2003}  " + name)
    }
    return value as String
  }

  private static func secrets(_ text: NSString) -> [Link] {
    guard text.range(of: "never print it)").location != NSNotFound else { return [] }
    return Secrets.saved(in: text as String).map {
      Link(range: $0.range, label: NSRange(location: $0.range.location, length: $0.name.utf16.count), path: Secrets.note, isSecret: true)
    }
  }

  private static func files(_ text: NSString) -> [Link] {
    guard text.range(of: "](").location != NSNotFound else { return [] }
    return pattern.matches(in: text as String, range: NSRange(location: 0, length: text.length)).compactMap { match in
      let destination = text.substring(with: match.range(at: 2))
      guard let path = destination.removingPercentEncoding else { return nil }
      let name = path.split(whereSeparator: { "/\\".contains($0) }).last.map(String.init)
      guard name == Message.plain(text.substring(with: match.range(at: 1))) else { return nil }
      return Link(range: match.range, label: match.range(at: 1), path: path)
    }
  }

  private func hidden(_ index: Int) -> Bool {
    all.contains { NSLocationInRange(index, $0.range) && !NSLocationInRange(index, $0.label) }
  }

  private func isIcon(_ index: Int) -> Bool { all.contains { $0.icon == index } }

  func textStorage(
    _ storage: NSTextStorage, didProcessEditing actions: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int
  ) {
    if actions.contains(.editedCharacters) { all = Self.find(storage.mutableString) }
  }

  /// Lays the links out again after an edit, which can make or break one beside what changed.
  func refresh(_ view: NSTextView) {
    guard all != drawn, let layout = view.layoutManager else { return }
    let length = view.textStorage?.length ?? 0
    let whole = NSRange(location: 0, length: length)
    let touched = (drawn + all).map { NSIntersectionRange($0.range, whole) }.filter { $0.length > 0 }
    layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
    layout.removeTemporaryAttribute(.toolTip, forCharacterRange: whole)
    for range in touched {
      layout.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
      layout.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
    }
    for link in all {
      layout.addTemporaryAttributes(link.isChip ? [.toolTip: link.path] : [.foregroundColor: NSColor.linkColor, .toolTip: link.path],
        forCharacterRange: link.label)
    }
    drawn = all
    view.needsDisplay = true
  }

  func layoutManager(
    _ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
    properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>, font: NSFont,
    forGlyphRange range: NSRange
  ) -> Int {
    guard !all.isEmpty else { return 0 }
    var changed = Array(UnsafeBufferPointer(start: properties, count: range.length))
    var found = false
    for index in 0..<range.length where hidden(characterIndexes[index]) {
      changed[index] = isIcon(characterIndexes[index]) ? .controlCharacter : .null
      found = true
    }
    guard found else { return 0 }
    layoutManager.setGlyphs(glyphs, properties: changed, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
    return range.length
  }

  func layoutManager(
    _ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
    forControlCharacterAt index: Int
  ) -> NSLayoutManager.ControlCharacterAction {
    isIcon(index) ? .whitespace : action
  }

  func layoutManager(
    _ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyph: Int, for container: NSTextContainer,
    proposedLineFragment line: NSRect, glyphPosition: NSPoint, characterIndex: Int
  ) -> NSRect {
    NSRect(x: glyphPosition.x, y: glyphPosition.y, width: all.first { $0.icon == characterIndex }?.isSecret == true ? Self.lockWidth : Self.iconWidth, height: line.height)
  }

  private static let lockWidth: CGFloat = 15
  private static let iconWidth: CGFloat = 18

  private func box(_ range: NSRange, in view: NSTextView) -> NSRect? {
    guard let layout = view.layoutManager, let container = view.textContainer, NSMaxRange(range) <= view.string.utf16.count
    else { return nil }
    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    return layout.boundingRect(forGlyphRange: glyphs, in: container)
      .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
  }

  /// One for each line it is on.
  private func boxes(_ range: NSRange, in view: NSTextView) -> [NSRect] {
    guard let layout = view.layoutManager, let container = view.textContainer, NSMaxRange(range) <= view.string.utf16.count else { return [] }
    var found: [NSRect] = []
    layout.enumerateEnclosingRects(
      forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
      withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
    ) { rect, _ in found.append(rect.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y).insetBy(dx: -2, dy: 0)) }
    return found
  }

  /// The reference under a point, and where on the line it is.
  func chip(at point: NSPoint, in view: NSTextView) -> (Link, NSRect)? {
    for link in all where link.key != nil {
      if let box = boxes(link.seen, in: view).first(where: { $0.contains(point) }) { return (link, box) }
    }
    return nil
  }

  /// The chips behind secrets and references, drawn before the text, as `ChipLayoutManager` draws its own.
  func drawChips(in view: NSTextView) {
    guard all.contains(where: \.isChip) else { return }
    // Inside the glass the system's fills are opaque greys meant for blending, which show as black
    // here, so the fill is taken from the plain appearance.
    let plain = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]).flatMap(NSAppearance.init(named:))
    (plain ?? view.effectiveAppearance).performAsCurrentDrawingAppearance {
      ChipLayoutManager.chip.setFill()
      for box in all.filter(\.isChip).flatMap({ boxes($0.seen, in: view) }) { NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill() }
    }
  }

  func drawIcons(in view: NSTextView) {
    let size = (view.font?.pointSize ?? 13) - 3
    for link in all {
      guard let index = link.icon, let box = box(NSRange(location: index, length: 1), in: view),
        let icon = NSImage(systemSymbolName: link.symbol ?? "lock.fill", accessibilityDescription: link.isSecret ? "Saved secret" : nil)?
          .withSymbolConfiguration(.init(pointSize: size, weight: .medium).applying(.init(paletteColors: [link.isSecret ? .systemGreen : .secondaryLabelColor])))
      else { continue }
      icon.draw(
        in: NSRect(x: box.midX - icon.size.width / 2, y: box.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height),
        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
  }

  /// The caret and the ends of a selection never stop inside a link.
  func adjusted(_ new: NSRange, from old: NSRange) -> NSRange {
    func inside(_ index: Int) -> Link? { all.first { index > $0.range.location && index < NSMaxRange($0.range) } }
    if new.length == 0 {
      guard let link = inside(new.location) else { return new }
      return NSRange(location: new.location > old.location ? NSMaxRange(link.range) : link.range.location, length: 0)
    }
    let start = inside(new.location)?.range.location ?? new.location
    let end = inside(NSMaxRange(new)).map { NSMaxRange($0.range) } ?? NSMaxRange(new)
    return NSRange(location: start, length: end - start)
  }
}
