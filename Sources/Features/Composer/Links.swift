import AppKit

/// Draws the file mentions of the draft as their names. The text stays the Markdown link that is sent.
final class Links: NSObject, NSLayoutManagerDelegate, NSTextStorageDelegate {
  struct Link: Equatable {
    var range: NSRange
    var label: NSRange
    var path: String
  }

  private(set) var all: [Link] = []
  private var drawn: [Link] = []

  private static let pattern = try! NSRegularExpression(
    pattern: #"(?<!!)\[((?:\\.|[^\]\[\\\n])+)\]\(([^()\s]+(?:\([^()\s]*\)[^()\s]*)*)\)"#)

  /// Only links as `Message.fileLink` writes them: the label is the name of what they point to.
  static func find(_ text: NSString) -> [Link] {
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
      layout.addTemporaryAttributes(
        [.foregroundColor: NSColor.linkColor, .toolTip: link.path], forCharacterRange: link.label)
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
      changed[index] = .null
      found = true
    }
    guard found else { return 0 }
    layoutManager.setGlyphs(glyphs, properties: changed, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
    return range.length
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
