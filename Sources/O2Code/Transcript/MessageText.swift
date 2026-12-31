import AppKit
import O2Core
import T3Kit

/// A person's message as they wrote it, with the links T3 puts in for files, threads, quotes and
/// other context shown as small chips.
enum MessageText {
  static func render(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> NSMutableAttributedString {
    let out = NSMutableAttributedString()
    var start = 0
    for secret in Secrets.saved(in: text) {
      out.append(links((text as NSString).substring(with: NSRange(location: start, length: secret.range.location - start)), attributes))
      out.append(chip(secret.name, attributes))
      start = NSMaxRange(secret.range)
    }
    out.append(links((text as NSString).substring(from: start), attributes))
    return out
  }

  /// A key that was kept out of the chat.
  private static func chip(_ name: String, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
    let out = NSMutableAttributedString(string: name + " ", attributes: attributes)
    out.append(BlockRenderer.symbol("lock.fill", color: .systemGreen, size: 10))
    out.addAttributes([.backgroundColor: ChipLayoutManager.chip, .toolTip: Secrets.note], range: NSRange(location: 0, length: out.length))
    if let style = attributes[.paragraphStyle] { out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length)) }
    return out
  }

  private static func links(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> NSMutableAttributedString {
    let out = NSMutableAttributedString()
    var rest = text[...]
    while let match = rest.firstMatch(of: /!?\[((?:\\.|[^\]\\\n])*)\]\(([^\s()]+(?:\([^\s()]*\)[^\s()]*)*)\)/) {
      out.append(NSAttributedString(string: String(rest[..<match.range.lowerBound]), attributes: attributes))
      out.append(link(String(match.1), String(match.2), attributes))
      rest = rest[match.range.upperBound...]
    }
    out.append(NSAttributedString(string: String(rest), attributes: attributes))
    return out
  }

  private static func link(_ label: String, _ target: String, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
    var attributes = attributes
    var title = label.replacing(/\\([\\\[\]`*_{}()#+\-.!~&<>])/) { String($0.1) }.replacing("&#91;", with: "[").replacing("&#93;", with: "]")
    if let quote = Quote(link: target) {
      title = "“\(quote.label)”"
      attributes[.toolTip] = quote.text
    } else if target.hasPrefix("t3-context://") {
      attributes[.toolTip] = title
    } else if let url = URL(string: target) {
      attributes[.link] = url
      attributes[.toolTip] = target.removingPercentEncoding ?? target
      if let scheme = url.scheme?.lowercased(), scheme.hasPrefix("http") {
        attributes[.foregroundColor] = NSColor.linkColor
        return NSAttributedString(string: title, attributes: attributes)
      }
    }
    attributes[.backgroundColor] = ChipLayoutManager.chip
    return NSAttributedString(string: title, attributes: attributes)
  }
}
