import AppKit
import O2Core

/// The look of code in diffs and files.
enum CodeStyle {
  static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
  static let lineHeight: CGFloat = 17
  static let width: CGFloat = ("0" as NSString).size(withAttributes: [.font: font]).width

  static var added: NSColor { .systemGreen.withAlphaComponent(0.13) }
  static var removed: NSColor { .systemRed.withAlphaComponent(0.13) }
  static var addedWords: NSColor { .systemGreen.withAlphaComponent(0.28) }
  static var removedWords: NSColor { .systemRed.withAlphaComponent(0.28) }
  static var found: NSColor { .findHighlightColor.withAlphaComponent(0.35) }
  static var current: NSColor { .findHighlightColor }

  /// The panel is a vibrant material, where system fills and dim text come out wrong in hand-drawn
  /// views. This draws with the plain light or dark colours instead.
  static func plainly(in view: NSView, _ draw: () -> Void) {
    let isDark = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    NSAppearance(named: isDark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance(draw)
  }

  static var paragraph: NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.tabStops = []
    style.defaultTabInterval = width * CGFloat(LineText.tabWidth)
    style.lineBreakMode = .byClipping
    return style
  }

  /// A line with its syntax colours.
  static func text(_ line: String, _ tokens: [Syntax.Token]) -> NSMutableAttributedString {
    let text = NSMutableAttributedString(string: line, attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
    for token in tokens where token.range.upperBound <= text.length {
      text.addAttribute(.foregroundColor, value: Syntax.color(token.kind), range: NSRange(location: token.range.lowerBound, length: token.range.count))
    }
    return text
  }

  /// Very long lines are cut where they are drawn: they come from minified files.
  static func shown(_ line: String) -> String {
    line.utf16.count <= 5_000 ? line : String(decoding: Array(line.utf16.prefix(5_000)), as: UTF16.self) + " …"
  }
}
