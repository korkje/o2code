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

/// Draws inline code on a rounded chip.
package nonisolated final class ChipLayoutManager: NSLayoutManager {
  package static let chip = NSColor.quaternarySystemFill

  package override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
    guard color == Self.chip else { return super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color) }
    color.setFill()
    for index in 0..<count {
      NSBezierPath(roundedRect: rects[index].insetBy(dx: -2, dy: 0), xRadius: 4, yRadius: 4).fill()
    }
  }
}
