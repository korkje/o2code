import AppKit
import O2Core
import T3Kit

/// A person's message as they wrote it, with the links T3 puts in for files, threads, quotes and
/// other context shown as small chips. Lists, headings, quotes and bold words look like what they
/// are, line by line, so every line break stays where it was put.
enum MessageText {
  /// Where the chips lead is found with the kind, id and name of what they stand for.
  static func render(
    _ text: String, _ attributes: [NSAttributedString.Key: Any], target: (_ kind: String, _ id: String, _ name: String) -> URL? = { _, _, _ in nil }
  ) -> NSMutableAttributedString {
    let out = chips(text, attributes)
    out.enumerateAttribute(reference, in: NSRange(location: 0, length: out.length)) { value, range, _ in
      guard let parts = value as? [String], let url = target(parts[0], parts[1], parts[2]) else { return }
      out.addAttribute(.link, value: url, range: range)
      if ["image", "file"].contains(parts[0]) { out.addAttribute(.toolTip, value: "Look at \(parts[2])", range: range) }
    }
    out.removeAttribute(reference, range: NSRange(location: 0, length: out.length))
    return out
  }

  /// On a chip until it is known where it leads: its kind, id and name.
  private static let reference = NSAttributedString.Key("o2.reference")

  private static func chips(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> NSMutableAttributedString {
    let out = NSMutableAttributedString()
    var rest = text[...]
    // Code between fences stands as code, without the fences.
    while let match = rest.firstMatch(of: /(?m)^(`{3,})[^`\n]*\n([\s\S]*?)\n?^\1[ \t]*$/) {
      out.append(lines(String(rest[..<match.range.lowerBound]), attributes))
      out.append(code(String(match.2), attributes))
      rest = rest[match.range.upperBound...]
    }
    out.append(lines(String(rest), attributes))
    return out
  }

  private static let step = 22.0

  private static func lines(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
    let out = NSMutableAttributedString()
    for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
      if index > 0 { out.append(NSAttributedString(string: "\n", attributes: out.length > 0 ? out.attributes(at: out.length - 1, effectiveRange: nil).filter { $0.key == .paragraphStyle || $0.key == .font } : attributes)) }
      out.append(self.line(String(line), attributes))
    }
    return out
  }

  private static func line(_ line: String, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
    guard let first = line.first(where: { $0 != " " && $0 != "\t" }), "-*+#>0123456789".contains(first), let base = attributes[.paragraphStyle] as? NSParagraphStyle else { return prose(line, attributes) }
    var attributes = attributes
    func style(_ change: (NSMutableParagraphStyle) -> Void) {
      guard let own = base.mutableCopy() as? NSMutableParagraphStyle else { return }
      change(own)
      attributes[.paragraphStyle] = own
    }
    if let match = line.wholeMatch(of: /([ \t]*)([-*+]|\d{1,4}[.)])[ \t]+(\S.*)/) {
      let depth = Double(min(4, match.1.replacing("\t", with: "  ").count / 2))
      style {
        $0.firstLineHeadIndent = depth * step + 4
        $0.headIndent = (depth + 1) * step
        $0.tabStops = [NSTextTab(textAlignment: .left, location: (depth + 1) * step)]
      }
      let isBullet = "-*+".contains(match.2)
      let out = NSMutableAttributedString(string: (isBullet ? "•" : String(match.2)) + "\t", attributes: attributes)
      if !isBullet { out.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: out.length)) }
      var words = String(match.3)
      if let task = words.prefixMatch(of: /\[([ xX])\][ \t]+/) {
        out.append(NSAttributedString(string: task.1 == " " ? "☐ " : "☑ ", attributes: attributes))
        words = String(words[task.range.upperBound...])
      }
      out.append(prose(words, attributes))
      return out
    }
    if let match = line.wholeMatch(of: /#{1,6}[ \t]+(\S.*)/) {
      attributes[.font] = NSFont.systemFont(ofSize: (attributes[.font] as? NSFont)?.pointSize ?? 14, weight: .semibold)
      return prose(String(match.1), attributes)
    }
    if let match = line.wholeMatch(of: />[ \t]?(.*)/) {
      attributes[.foregroundColor] = NSColor.secondaryLabelColor
      style { ($0.firstLineHeadIndent, $0.headIndent) = (14, 14) }
      return prose(String(match.1), attributes)
    }
    return prose(line, attributes)
  }

  private static func code(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
    var attributes = attributes
    attributes[.font] = NSFont.monospacedSystemFont(ofSize: ((attributes[.font] as? NSFont)?.pointSize ?? 14) - 1.5, weight: .regular)
    return NSAttributedString(string: text, attributes: attributes)
  }

  private static func prose(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> NSMutableAttributedString {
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
    out.addAttributes([.backgroundColor: ChipLayoutManager.chipInBubble, .toolTip: Secrets.note], range: NSRange(location: 0, length: out.length))
    if let style = attributes[.paragraphStyle] { out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length)) }
    return out
  }

  private static func links(_ text: String, _ attributes: [NSAttributedString.Key: Any]) -> NSMutableAttributedString {
    let out = NSMutableAttributedString()
    var rest = text[...]
    func plain(_ text: Substring) {
      var rest = text
      while let match = rest.firstMatch(of: /`([^`\n]+)`/) {
        out.append(words(rest[..<match.range.lowerBound], attributes))
        out.append(code(String(match.1), attributes))
        rest = rest[match.range.upperBound...]
      }
      out.append(words(rest, attributes))
    }
    while let match = rest.firstMatch(of: /!?\[((?:\\.|[^\]\\\n])*)\]\(([^\s()]+(?:\([^\s()]*\)[^\s()]*)*)\)/) {
      plain(rest[..<match.range.lowerBound])
      out.append(link(String(match.1), String(match.2), attributes))
      rest = rest[match.range.upperBound...]
    }
    plain(rest)
    return out
  }

  private static func words(_ text: Substring, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
    let out = NSMutableAttributedString()
    var rest = text
    while let match = rest.firstMatch(of: /\*\*([^\s*](?:[^*\n]*[^\s*])?)\*\*/) {
      out.append(NSAttributedString(string: String(rest[..<match.range.lowerBound]), attributes: attributes))
      var bold = attributes
      bold[.font] = NSFont.systemFont(ofSize: (attributes[.font] as? NSFont)?.pointSize ?? 14, weight: .semibold)
      out.append(NSAttributedString(string: String(match.1), attributes: bold))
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
      let parts = target.split(separator: "/")
      if parts.count == 4 {
        attributes[reference] = [String(parts[2]), String(parts[3]), title]
        return named(title, DraftContext.symbol(String(parts[2])), attributes)
      }
    } else if let url = URL(string: target) {
      attributes[.link] = url
      attributes[.toolTip] = target.removingPercentEncoding ?? target
      if let scheme = url.scheme?.lowercased(), scheme.hasPrefix("http") {
        attributes[.foregroundColor] = NSColor.linkColor
        return NSAttributedString(string: title, attributes: attributes)
      }
      return named(title, DraftContext.symbol("file"), attributes)
    }
    attributes[.backgroundColor] = ChipLayoutManager.chipInBubble
    return NSAttributedString(string: title, attributes: attributes)
  }

  /// A chip with a symbol, which stays on the line its name starts on.
  private static func named(_ title: String, _ symbol: String, _ attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
    let out = NSMutableAttributedString(attributedString: BlockRenderer.symbol(symbol, color: .secondaryLabelColor, size: 11))
    out.append(NSAttributedString(string: "\u{2009}\u{2060}" + title))
    out.addAttributes(attributes, range: NSRange(location: 0, length: out.length))
    out.addAttribute(.backgroundColor, value: ChipLayoutManager.chipInBubble, range: NSRange(location: 0, length: out.length))
    return out
  }
}
