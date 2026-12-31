import AppKit
import O2Core

/// Draws the file mentions and saved secrets of the draft as their names. The text stays what is sent.
final class Links: NSObject, NSLayoutManagerDelegate, NSTextStorageDelegate {
  struct Link: Equatable {
    var range: NSRange
    var label: NSRange
    var path: String
    var isSecret = false

    /// The space after a secret's name, where its lock is drawn.
    var lock: Int? { isSecret ? NSMaxRange(label) : nil }
  }

  private(set) var all: [Link] = []
  private var drawn: [Link] = []

  private static let pattern = try! NSRegularExpression(
    pattern: #"(?<!!)\[((?:\\.|[^\]\[\\\n])+)\]\(([^()\s]+(?:\([^()\s]*\)[^()\s]*)*)\)"#)

  /// Only links as `Message.fileLink` writes them: the label is the name of what they point to.
  static func find(_ text: NSString) -> [Link] {
    files(text) + secrets(text)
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

  private func isLock(_ index: Int) -> Bool { all.contains { $0.lock == index } }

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
      layout.addTemporaryAttributes(link.isSecret ? [.toolTip: link.path] : [.foregroundColor: NSColor.linkColor, .toolTip: link.path],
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
      changed[index] = isLock(characterIndexes[index]) ? .controlCharacter : .null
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
    isLock(index) ? .whitespace : action
  }

  func layoutManager(
    _ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyph: Int, for container: NSTextContainer,
    proposedLineFragment line: NSRect, glyphPosition: NSPoint, characterIndex: Int
  ) -> NSRect {
    NSRect(x: glyphPosition.x, y: glyphPosition.y, width: Self.lockWidth, height: line.height)
  }

  private static let lockWidth: CGFloat = 15

  private func box(_ range: NSRange, in view: NSTextView) -> NSRect? {
    guard let layout = view.layoutManager, let container = view.textContainer, NSMaxRange(range) <= view.string.utf16.count
    else { return nil }
    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    return layout.boundingRect(forGlyphRange: glyphs, in: container)
      .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
  }

  /// The chips behind saved secrets, drawn before the text, as `ChipLayoutManager` draws its own.
  func drawChips(in view: NSTextView) {
    guard all.contains(where: \.isSecret) else { return }
    // Inside the glass the system's fills are opaque greys meant for blending, which show as black
    // here, so the fill is taken from the plain appearance.
    let plain = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]).flatMap(NSAppearance.init(named:))
    for link in all where link.isSecret {
      guard let box = box(NSRange(location: link.label.location, length: link.label.length + 1), in: view) else { continue }
      (plain ?? view.effectiveAppearance).performAsCurrentDrawingAppearance {
        ChipLayoutManager.chip.setFill()
        NSBezierPath(roundedRect: box.insetBy(dx: -2, dy: 0), xRadius: 4, yRadius: 4).fill()
      }
    }
  }

  func drawLocks(in view: NSTextView) {
    guard all.contains(where: \.isSecret) else { return }
    let style = NSImage.SymbolConfiguration(pointSize: (view.font?.pointSize ?? 13) - 3, weight: .medium)
      .applying(.init(paletteColors: [.systemGreen]))
    guard let lock = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Saved secret")?.withSymbolConfiguration(style)
    else { return }
    for index in all.compactMap(\.lock) {
      guard let box = box(NSRange(location: index, length: 1), in: view) else { continue }
      let size = lock.size
      lock.draw(in: NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height),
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
