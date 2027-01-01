import Foundation

/// Goes on with a Markdown list or quote when a line is added to it.
enum Lists {
  struct Edit: Equatable {
    var range: NSRange
    var text: String
  }

  private struct Item {
    var start: Int
    var indent: String
    var marker: String
    var next: String
    var isEmpty: Bool
  }

  private static func item(_ text: NSString, at caret: Int) -> Item? {
    guard caret <= text.length else { return nil }
    let start = text.lineRange(for: NSRange(location: caret, length: 0)).location
    let line = text.substring(with: NSRange(location: start, length: caret - start))
    guard let match = line.firstMatch(of: /^([ \t]*)((?:>[ ]?)+|[-*+][ ](?:\[[ xX]\][ ])?|(\d{1,9})([.)])[ ](?:\[[ xX]\][ ])?)/) else { return nil }
    let marker = String(match.2)
    var next = marker.replacing(/\[[xX]\]/, with: "[ ]")
    if let number = match.3.flatMap({ Int($0) }), let point = match.4 { next = "\(number + 1)\(point)" + next.drop { $0.isNumber }.dropFirst() }
    return Item(start: start, indent: String(match.1), marker: marker, next: next, isEmpty: line.dropFirst(match.0.count).allSatisfy(\.isWhitespace))
  }

  /// The next item, or the end of the list where the one at hand has nothing in it.
  static func newline(_ text: NSString, at caret: Int) -> Edit? {
    guard let item = item(text, at: caret) else { return nil }
    if item.isEmpty { return Edit(range: NSRange(location: item.start, length: caret - item.start), text: "") }
    return Edit(range: NSRange(location: caret, length: 0), text: "\n" + item.indent + item.next)
  }

  /// A level in or out. As wide as the marker, which is what makes it a level in Markdown.
  static func shift(_ text: NSString, at caret: Int, out: Bool) -> Edit? {
    guard let item = item(text, at: caret), !item.marker.hasPrefix(">") else { return nil }
    let width = item.marker.first?.isNumber == true ? (item.marker.firstIndex(of: " ").map { item.marker.distance(from: item.marker.startIndex, to: $0) + 1 } ?? 3) : 2
    if !out { return Edit(range: NSRange(location: item.start, length: 0), text: String(repeating: " ", count: width)) }
    let held = item.indent.hasPrefix("\t") ? 1 : min(width, item.indent.prefix { $0 == " " }.count)
    return held == 0 ? nil : Edit(range: NSRange(location: item.start, length: held), text: "")
  }
}
