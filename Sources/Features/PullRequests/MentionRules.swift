import Foundation
import T3Kit

/// What `@login`, `#123` and GitLab `!123` complete while being typed (T3's
/// packages/shared/src/pullRequestComposerTrigger.ts). Offsets are UTF-16, as a text view counts.
nonisolated enum Mentions {
  /// What the pull request's host can complete; absent fields complete nothing.
  struct Support: Equatable {
    var mentions = false
    var sigils: [String] = []

    var isEmpty: Bool { !mentions && sigils.isEmpty }

    init(mentions: Bool = false, sigils: [String] = []) { (self.mentions, self.sigils) = (mentions, sigils) }

    init(capabilities: JSON?) {
      mentions = capabilities?["mentions"]?.bool == true
      sigils = (capabilities?["referenceSigils"]?.array ?? []).compactMap(\.string).filter { $0 == "#" || $0 == "!" }
    }
  }

  struct Trigger: Equatable {
    var sigil: String
    var query: String
    var range: NSRange

    var isMention: Bool { sigil == "@" }
  }

  struct Suggestion: Equatable, Identifiable {
    /// What goes into the text.
    var token: String
    var detail = ""
    var kind = "person"
    var state = ""
    var id: String { token }
  }

  static let debounce = Duration.milliseconds(200)
  static let limit = 8

  /// Full-width and script punctuation bounds a word as a space does.
  private static func isScriptPunctuation(_ unit: unichar) -> Bool {
    guard (0x3000...0x303F).contains(unit) || (0xFF00...0xFFEF).contains(unit) || [0x060C, 0x061B, 0x061F, 0x06D4].contains(unit),
      let scalar = Unicode.Scalar(unit) else { return false }
    switch scalar.properties.generalCategory {
    case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation,
      .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: return true
    default: return false
    }
  }

  private static func isBoundary(_ unit: unichar) -> Bool {
    // What JavaScript counts as space.
    if unit == 0xFEFF || Unicode.Scalar(unit).map({ $0.properties.isWhitespace && unit != 0x85 }) == true { return true }
    return isScriptPunctuation(unit)
  }

  // Only a mention may open parentheses: `(#12` is as likely a link's anchor as a reference.
  private static let token = try! NSRegularExpression(
    pattern: #"\A(?:(\(*)@([\p{L}\p{N}_][\p{L}\p{M}\p{N}_.-]*)?|([#!])([\p{L}\p{N}_-][\p{L}\p{M}\p{N}_-]*)?)\z"#)

  /// The word being typed at the caret, when the caret sits at its end and the host completes its sigil.
  static func detect(_ text: NSString, at cursor: Int, support: Support) -> Trigger? {
    let end = max(0, min(text.length, cursor))
    let next: unichar? = end < text.length ? text.character(at: end) : nil
    let closes = next == unichar(UInt8(ascii: ")"))
    if let next, !isBoundary(next), !closes { return nil }
    var start = end
    while start > 0, !isBoundary(text.character(at: start - 1)) { start -= 1 }
    let word = text.substring(with: NSRange(location: start, length: end - start)) as NSString
    guard let match = token.firstMatch(in: word as String, range: NSRange(location: 0, length: word.length)) else { return nil }
    func group(_ index: Int) -> String {
      let range = match.range(at: index)
      return range.location == NSNotFound ? "" : word.substring(with: range)
    }
    let sigil = group(3)
    if !sigil.isEmpty {
      guard !closes, support.sigils.contains(sigil) else { return nil }
      return Trigger(sigil: sigil, query: group(4), range: NSRange(location: start, length: end - start))
    }
    guard support.mentions else { return nil }
    let open = group(1).utf16.count
    return Trigger(sigil: "@", query: group(2), range: NSRange(location: start + open, length: end - start - open))
  }

  /// Puts the token where the trigger was and leaves the caret past the space after it. Before `)` or
  /// script punctuation no space is added and the caret stays at the token's end, where the trigger is
  /// found again: `stillTriggers` says to keep the list closed until the text changes.
  static func insert(_ token: String, into text: NSString, at trigger: Trigger) -> (range: NSRange, text: String, cursor: Int, stillTriggers: Bool) {
    let end = NSMaxRange(trigger.range)
    let following: unichar? = end < text.length ? text.character(at: end) : nil
    let stillTriggers = following.map { $0 == unichar(UInt8(ascii: ")")) || isScriptPunctuation($0) } == true
    let spaced = following == 32 || following == 9
    let inserted = stillTriggers || spaced ? token : token + " "
    let cursor = trigger.range.location + inserted.utf16.count + (spaced ? 1 : 0)
    return (trigger.range, inserted, cursor, stillTriggers)
  }

  private static let searchUnits = 100

  /// What a debounce delays: the sigil and its host search.
  static func key(_ trigger: Trigger) -> String {
    // Only an oversized query is composed: some hosts route on a short query's UTF-16 length.
    let long = trigger.query.utf16.count > searchUnits
    let query = (long ? trigger.query.precomposedStringWithCanonicalMapping : trigger.query) as NSString
    var end = min(searchUnits, query.length)
    if end < query.length, UTF16.isLeadSurrogate(query.character(at: end - 1)), UTF16.isTrailSurrogate(query.character(at: end)) { end -= 1 }
    return trigger.sigil + query.substring(to: end)
  }

  private static func canonical(_ query: String) -> String {
    guard !query.isEmpty, query.allSatisfy({ ("0"..."9").contains($0) }) else { return query }
    let trimmed = query.drop { $0 == "0" }
    return trimmed.isEmpty ? "0" : String(trimmed)
  }

  /// The search to send given a debounced key. Until a key for this sigil settles, the host is asked for
  /// its unsearched list, which narrows here, so a burst of typing sends one query.
  static func search(_ trigger: Trigger, settled: String?) -> String? {
    guard let settled, settled.hasPrefix(trigger.sigil) else { return nil }
    let query = String(settled.dropFirst(trigger.sigil.count))
    if query.isEmpty { return nil }
    return trigger.isMention ? query : canonical(query)
  }

  private static let latin = try! NSRegularExpression(pattern: #"\p{Script=Latin}\p{M}*"#)
  private static let letters: [Character: String] = [
    "đ": "d", "ð": "d", "ß": "ss", "ł": "l", "ø": "o", "æ": "ae", "œ": "oe", "þ": "th", "ħ": "h", "ı": "i", "ĸ": "q", "ŋ": "n", "ŧ": "t",
  ]

  /// Lowercase with accents off Latin letters, and final sigma as any other (foldSearchText).
  static func fold(_ text: String) -> String {
    let lower = text.lowercased()
    if lower.utf8.allSatisfy({ $0 < 128 }) { return lower }
    let out = NSMutableString(string: lower.precomposedStringWithCanonicalMapping)
    for match in latin.matches(in: out as String, range: NSRange(location: 0, length: out.length)).reversed() {
      let letter = out.substring(with: match.range).map { letters[$0] ?? String($0) }.joined()
      out.replaceCharacters(in: match.range, with: letter.decomposedStringWithCompatibilityMapping
        .unicodeScalars.filter { !(0x300...0x36F).contains($0.value) }.reduce(into: "") { $0.unicodeScalars.append($1) })
    }
    return (out as String).replacingOccurrences(of: "ς", with: "σ")
  }

  private static func holds(_ text: String, _ needle: String) -> Bool { needle.isEmpty || fold(text).contains(needle) }

  static func people(_ users: [JSON], typed: String, limit: Int) -> [JSON] {
    let needle = fold(typed)
    return Array(users.lazy.filter { holds($0["login"]?.string ?? "", needle) || $0["name"]?.string.map { holds($0, needle) } == true }.prefix(limit))
  }

  /// Candidates the typed sigil links, by number prefix or title.
  static func references(_ candidates: [JSON], sigil: String, query: String, limit: Int) -> [JSON] {
    let needle = fold(query)
    let number = canonical(needle)
    return Array(candidates.lazy.filter { candidate in
      candidate["reference"]?.string?.hasPrefix(sigil) == true
        && (number.isEmpty || candidate["number"]?.int.map { String($0).hasPrefix(number) } == true || holds(candidate["title"]?.string ?? "", needle))
    }.prefix(limit))
  }

  /// The host's options, narrowed to what is typed now.
  static func suggestions(_ trigger: Trigger, from options: JSON?, limit: Int = Mentions.limit) -> [Suggestion] {
    if trigger.isMention {
      return people(options?["authors"]?.array ?? [], typed: trigger.query, limit: limit).compactMap { actor in
        guard let login = actor["login"]?.string, !login.isEmpty else { return nil }
        let name = actor["name"]?.string ?? ""
        return Suggestion(token: "@\(login)", detail: name == login ? "" : name)
      }
    }
    return references(options?["references"]?.array ?? [], sigil: trigger.sigil, query: trigger.query, limit: limit).compactMap { candidate in
      guard let reference = candidate["reference"]?.string else { return nil }
      return Suggestion(token: reference, detail: candidate["title"]?.string ?? "",
                        kind: candidate["kind"]?.string ?? "", state: candidate["state"]?.string ?? "")
    }
  }
}
