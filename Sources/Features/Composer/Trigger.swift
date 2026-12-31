import Foundation

/// What is being typed at the caret that opens a menu. T3's `detectComposerTrigger`.
struct Trigger: Equatable {
  enum Kind: Equatable { case path, pullRequest, slash, skill }
  var kind: Kind
  var query: String
  var range: NSRange

  /// Punctuation of CJK and full-width text, which starts a mention like a space does.
  private static let punctuation = #"[[\p{P}\p{S}]&&[\u3000-\u303F\uFF00-\uFFEF\u060C\u061B\u061F\u06D4]]"#
  private static let amount = #"\p{Nd}[\p{Nd},._٫٬]*(?![\p{Nd},._٫٬])(?:[kK]|[mMbBtT]n?|[eE]\p{Nd}+)?"#
  /// `$5`, `€9.99` and `$10k` are money, not skills.
  private static let money = pattern(
    #"^[.٫]?"# + amount + #"(?:[-–]\p{Sc}?(?:"# + amount + #")?)?(?:\+[A-Za-z]*|%)?(?:/(?:\p{Nd}+(?:[.٫]\p{Nd}+)?)?[A-Za-z]*)*[.,;:!?\p{Pe}*~"'«“‘‹’”»›…]*$"#)
  private static let pullRequest = pattern(#"(?:^|\p{Ps}|"# + punctuation + #")#([\p{L}\p{N}][\p{L}\p{M}\p{N}_-]*)?$"#)
  private static let skill = pattern(#"(?:^|(?<="# + punctuation + #"))\p{Sc}((?:(?!"# + punctuation + #")\S)*)$"#)
  private static let colon = pattern(#"(?:^|(?<="# + punctuation + #")):(?=[\p{L}\p{N}_-]|$)((?:(?!"# + punctuation + #")\S)*)$"#)
  private static let path = pattern(#"(?:^|(?<=^\()|(?<="# + punctuation + #"))@((?:(?!"# + punctuation + #"@)\S)*)$"#)
  private static let lines = pattern(#"[^:]:[0-9]+(?:-[0-9]+)?[^A-Za-z0-9_/\\]*$"#)

  private static func pattern(_ source: String) -> NSRegularExpression { try! NSRegularExpression(pattern: source) }

  private static func find(_ regex: NSRegularExpression, in text: String) -> (start: Int, group: String)? {
    let value = text as NSString
    guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: value.length)) else { return nil }
    let group = match.numberOfRanges > 1 && match.range(at: 1).location != NSNotFound ? value.substring(with: match.range(at: 1)) : ""
    return (match.range.location, group)
  }

  static func detect(_ text: NSString, at cursorInput: Int) -> Self? {
    let cursor = min(max(cursorInput, 0), text.length)
    let space = text.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards, range: NSRange(location: 0, length: cursor))
    let start = space.location == NSNotFound ? 0 : NSMaxRange(space)
    guard start < cursor else { return nil }
    let token = text.substring(with: NSRange(location: start, length: cursor - start))
    func trigger(_ kind: Kind, _ query: String, from location: Int) -> Self {
      Self(kind: kind, query: query, range: NSRange(location: location, length: cursor - location))
    }
    if token.hasPrefix("/") {
      // A second slash or backslash makes the whole word a path, also when the caret is before it.
      let after = NSRange(location: start + 1, length: text.length - start - 1)
      let next = text.rangeOfCharacter(from: .whitespacesAndNewlines, range: after)
      let end = next.location == NSNotFound ? text.length : next.location
      let rest = text.substring(with: NSRange(location: start + 1, length: max(end - start - 1, 0)))
      if rest.contains("/") || rest.contains("\\") { return nil }
      return trigger(.slash, String(token.dropFirst()), from: start)
    }
    let first = token.unicodeScalars.first
    if first != "@" && first?.properties.generalCategory != .currencySymbol, let found = find(pullRequest, in: token) {
      return trigger(.pullRequest, found.group, from: cursor - found.group.utf16.count - 1)
    }
    if let found = find(colon, in: token) { return trigger(.skill, found.group, from: start + found.start) }
    if let found = find(skill, in: token) {
      return find(money, in: found.group) == nil ? trigger(.skill, found.group, from: start + found.start) : nil
    }
    guard let found = find(path, in: token), find(lines, in: found.group) == nil else { return nil }
    // The `)` that closes `(@src/a.ts)` ends the mention.
    if found.start > 0, (token as NSString).substring(with: NSRange(location: found.start - 1, length: 1)) == "(",
      found.group.components(separatedBy: ")").count > found.group.components(separatedBy: "(").count {
      return nil
    }
    return trigger(.path, found.group, from: start + found.start)
  }

  /// Menus stay out of Markdown code: inside a fence, or between backticks on one line.
  static func inCode(_ text: NSString, at cursor: Int) -> Bool {
    guard text.range(of: "`").location != NSNotFound || text.range(of: "~~~").location != NSNotFound else { return false }
    let before = text.substring(to: min(cursor, text.length))
    var fence: Character?
    var last = Substring()
    for line in before.split(separator: "\n", omittingEmptySubsequences: false) {
      last = line
      let trimmed = line.drop { $0 == " " || $0 == "\t" || $0 == ">" }
      guard let mark = trimmed.first, mark == "`" || mark == "~", trimmed.prefix(3) == String(repeating: mark, count: 3)[...] else { continue }
      if fence == nil { fence = mark } else if fence == mark { fence = nil }
    }
    return fence != nil || last.count(where: { $0 == "`" }) % 2 == 1
  }

  /// Sending trims the message, so a trigger after only white space still starts it.
  func startsMessage(_ text: NSString) -> Bool {
    text.substring(to: range.location).allSatisfy(\.isWhitespace)
  }
}
