import AppKit

extension NSTextBlock {
  /// Layout skips a block without a width as soon as its paragraph has line or paragraph spacing.
  package nonisolated func fillLine() { setContentWidth(100, type: .percentageValueType) }

  /// The frame a block is asked to draw includes its margins.
  package nonisolated func withoutMargins(_ frame: NSRect) -> NSRect {
    func margin(_ edge: NSRectEdge) -> Double { width(for: .margin, edge: edge) }
    return NSRect(
      x: frame.minX + margin(.minX), y: frame.minY + margin(.minY),
      width: frame.width - margin(.minX) - margin(.maxX), height: frame.height - margin(.minY) - margin(.maxY))
  }
}

/// A paragraph box with rounded corners: message bubbles, code and cards.
package nonisolated final class RoundedBlock: NSTextBlock {
  private let fill: NSColor
  private let radius: Double

  package init(fill: NSColor, radius: Double, padding: NSSize, margin: NSEdgeInsets = .init()) {
    self.fill = fill
    self.radius = radius
    super.init()
    fillLine()
    for edge in [NSRectEdge.minX, .maxX] { setWidth(padding.width, type: .absoluteValueType, for: .padding, edge: edge) }
    for edge in [NSRectEdge.minY, .maxY] { setWidth(padding.height, type: .absoluteValueType, for: .padding, edge: edge) }
    setWidth(margin.left, type: .absoluteValueType, for: .margin, edge: .minX)
    setWidth(margin.top, type: .absoluteValueType, for: .margin, edge: .minY)
    setWidth(margin.bottom, type: .absoluteValueType, for: .margin, edge: .maxY)
  }

  required init?(coder: NSCoder) { fatalError("not archived") }

  package override func drawBackground(withFrame frame: NSRect, in view: NSView?, characterRange: NSRange, layoutManager: NSLayoutManager) {
    fill.setFill()
    NSBezierPath(roundedRect: withoutMargins(frame), xRadius: radius, yRadius: radius).fill()
  }
}

/// A bar down the left side of quoted text.
package nonisolated final class QuoteBlock: NSTextBlock {
  package override init() {
    super.init()
    fillLine()
    setWidth(14, type: .absoluteValueType, for: .padding, edge: .minX)
    setWidth(10, type: .absoluteValueType, for: .margin, edge: .maxY)
  }

  required init?(coder: NSCoder) { fatalError("not archived") }

  package override func drawBackground(withFrame frame: NSRect, in view: NSView?, characterRange: NSRange, layoutManager: NSLayoutManager) {
    let frame = withoutMargins(frame)
    NSColor.separatorColor.setFill()
    NSBezierPath(roundedRect: NSRect(x: frame.minX, y: frame.minY, width: 3, height: frame.height), xRadius: 1.5, yRadius: 1.5).fill()
  }
}

extension NSAttributedString.Key {
  /// Text that shows only while the pointer is on the message with this id.
  /// On what a person or an agent said, which is what Find in Thread looks in.
  package nonisolated static let said = NSAttributedString.Key("o2.said")
  package nonisolated static let shownWithPointerOn = NSAttributedString.Key("o2.shownWithPointerOn")
}

/// Draws inline code on a rounded chip.
package nonisolated final class ChipLayoutManager: NSLayoutManager {
  package static let chip = NSColor.quaternarySystemFill
  /// The same in a person's message, which has a background already.
  package static let chipInBubble = NSColor.secondarySystemFill
  /// The message the pointer is on.
  package var pointedAt: String?

  /// Leaves out the small lines under messages the pointer is not on. They keep their place, so
  /// nothing moves when they show.
  package override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
    guard let textStorage else { return }
    textStorage.enumerateAttribute(.shownWithPointerOn, in: characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)) { owner, range, _ in
      if let owner = owner as? String, owner != pointedAt { return }
      super.drawGlyphs(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil), at: origin)
    }
  }

  package override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
    guard color == Self.chip || color == Self.chipInBubble else { return super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color) }
    color.setFill()
    // The text system fills by replacing, which would cut a hole in the bubble behind.
    NSGraphicsContext.current?.compositingOperation = .sourceOver
    for index in 0..<count {
      NSBezierPath(roundedRect: rects[index].insetBy(dx: -2, dy: 0), xRadius: 4, yRadius: 4).fill()
    }
  }
}
