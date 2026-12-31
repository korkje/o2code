import Foundation

/// A word the person wants spelled their way, with the ways it tends to be misheard.
nonisolated struct DictionaryWord: Codable, Hashable, Sendable {
  var term: String
  var aliases: [String]
}

/// T3's rules for dictated words: the space around them, filler words and the dictionary.
nonisolated enum Words {
  // MARK: Spacing (controller.ts, resolveTranscriptCommit)

  private static let spaceless: Set<String> = ["ja", "zh", "cmn", "yue", "th", "lo", "km", "my"]
  private static let scripts = ["Latin", "Cyrillic", "Greek", "Hebrew", "Hangul", "Bengali", "Devanagari", "Arabic"]
    .map { "\\p{Script=\($0)}" }.joined()
  private static let marks = "[.!?,:;)\\]}'\"।॥؟،؛۔]"

  /// The words with the spaces they need between the text before and after them.
  static func spaced(_ words: String, before: String, after: String, language: String) -> String {
    let language = base(language)
    guard !spaceless.contains(language) else { return words }
    let auto = language == "auto"
    let french = language == "fr"
    let head = before as NSString
    var mark = head.length
    while mark > 0, head.substring(with: NSRange(location: mark - 1, length: 1)).matches("\\p{M}") { mark -= 1 }
    let start = max(0, mark - 3)
    let left = head.substring(with: NSRange(location: start, length: head.length - start))
    let right = (after as NSString).substring(to: min(3, after.utf16.count))

    let leftEdge = auto ? "(?:(?![\\p{M}\\p{Pd}])[\(scripts)0-9]\\p{M}*|\(marks))\\z" : "(?:\\p{L}|\\p{M}|\\p{N}|\(marks))\\z"
    let rightEdge = auto ? "^(?:[(\\[{'\"]|(?!\\p{P})[\(scripts)0-9])" : "^[\\p{L}\\p{M}\\p{N}(\\[{'\"]"
    // A quotation mark closes when it hugs the text before it and opens when it hugs the text after.
    let closes = french
      ? "(?:[^\\s\\p{Ps}\\p{Pi}](?:[“”»›…]|\\p{Zs}[»›])|[«‹])\\z"
      : "[^\\s\\p{Ps}\\p{Pi}](?:[“”«»‹›…]|[\\x{00A0}\\x{202F}][»›])\\z"
    let opens = french ? "^(?:[“”«»‹›„]|[«‹]\\p{Zs})[\\p{L}\\p{N}]" : "^(?:[“”«»‹›„]|[«‹][\\x{00A0}\\x{202F}])[\\p{L}\\p{N}]"

    let needsLeft = (!auto || words.matches("^(?!\\p{P})[\(scripts)\\p{N}]"))
      && (left.matches(leftEdge) || (left.matches(closes) && !words.matches("^\\p{P}")))
      && (right.isEmpty || right.matches("^\\s"))
    let needsRight = (!auto || words.matches("(?![\\p{M}\\p{Pd}])[\(scripts)\\p{N}]\\p{M}*\\z"))
      && (right.matches(rightEdge) || right.matches(opens))
      && (left.isEmpty || left.matches("\\s\\z"))
    return (needsLeft ? " " : "") + words + (needsRight ? " " : "")
  }

  private static func base(_ language: String) -> String {
    String(language.prefix { $0 != "-" && $0 != "_" }).lowercased()
  }

  // MARK: Filler words (fillerWords.ts)

  private static let universalFillers = ["uh", "uhm", "umm", "uhh", "uhhh", "ehh", "ehm", "ahm", "hmm", "hm", "mmm", "хм", "ммм"]
  private static let languageFillers = ["en": ["um", "ah", "eh"], "de": ["äh", "ähm"], "fr": ["euh"], "pl": ["yyy", "yyyy", "eee", "eeee"]]

  /// Takes out hesitation sounds, with the commas and full stops that only belonged to them.
  static func withoutFillers(_ text: String, language: String, cue: String = "") -> String {
    let words = universalFillers + (languageFillers[base(language)] ?? [])
    let letter = "[\\p{L}\\p{M}\\p{N}_]"
    let space = "[^\\S\\r\\n]"
    let commas = ",，،、､"
    let cueWords = cue.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+")
    let cuePattern = "(?:\(cueWords.isEmpty ? "(?!)" : cueWords))(?!\(letter))"
    // A dot inside a name such as hmm.ai is not a sentence end.
    let filler = "(?!\(cuePattern))(?:\(words.joined(separator: "|")))(?!\\.?\(letter))"
    let notCue = "(?!(?<!\(letter))\(cuePattern))"
    let comma = "\(notCue)[\(commas)]"
    // An ASCII mark glued to what follows starts the next token: !important, :root, !=.
    let nextToken = "(?![!?:;]+\\.*[^\\s\(commas)\\p{Terminal_Punctuation}\\p{Pe}\\p{Pf}\"'“‘«…\\x{2013}\\x{2014}]|[:;]\\))"
    let ending = "(?:\(space)+(?!\\.))?(?:\(notCue)\(nextToken)(?![\(commas)])[\\p{Terminal_Punctuation}…])+"
    let pattern = "(?<!\(letter))(\(cuePattern))|(?<!\(space))((?:\(space)*\(comma)){0,3}\(space)*)(?<!\(letter))\(filler)"
      + "(?:(?:\(comma)|\(space))+\(filler))*(?:\(comma))?(\(ending)|\\s*$)?"

    let source = text as NSString
    var out = ""
    var copied = 0
    for match in regex(pattern, .caseInsensitive).matches(in: text, range: NSRange(location: 0, length: source.length)) {
      let at = match.range.location
      out += source.substring(with: NSRange(location: copied, length: at - copied))
      copied = NSMaxRange(match.range)
      func group(_ index: Int) -> String {
        let range = match.range(at: index)
        return range.location == NSNotFound ? "" : source.substring(with: range)
      }
      let (kept, separator, end) = (group(1), group(2), group(3))
      if !kept.isEmpty {
        out += kept
        continue
      }
      if end.isEmpty && copied < source.length {
        out += separator
        continue
      }
      let before = source.substring(to: at)
      let after = source.substring(from: at)
      let afterWord = before.matches("[\\p{L}\\p{M}\\p{N}\\p{Sc}\\p{So}_%#][\\p{Pe}\\p{Pf}\"'“‘«]*\\z")
        || (before.matches("[\\p{L}\\p{M}\\p{N}\\p{Sc}\\p{So}_%#]\\s»\\z") && after.matches("^[\\s,]"))
      let afterSentence = before.isEmpty || before.matches("[\\r\\n]\\z")
        || before.matches("[\\p{Sentence_Terminal}…][\\p{Pe}\\p{Pf}\"'“‘«\\s]*\\z")
      // The period before a comma ends an abbreviation (etc., uh?), not the sentence.
      let afterComma = separator.matches("\\S")
      let ownsEnding = !afterComma && afterSentence ? !end.matches("…|\\.\\.") : end.matches("^[.。．｡।۔]\\z")
      if !afterWord && ownsEnding { continue }
      out += afterWord || afterComma ? end : separator + end
    }
    out += source.substring(from: copied)
    return out.replacing("[^\\S\\r\\n]{2,}", with: " ")
      .replacing("[^\\S\\r\\n]*([\\r\\n])[^\\S\\r\\n]*", with: "$1")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // MARK: Dictionary (customWords.ts, applySpeechAliases)

  /// Rewrites each alias, and each term in another case, to the spelling the person wants.
  static func corrected(_ text: String, _ dictionary: [DictionaryWord]) -> String {
    var lookup: [String: String] = [:]
    for entry in dictionary.prefix(100) {
      let named = normal(entry.term)
      guard !named.isEmpty, named.count <= 50 else { continue }
      let preferred = lookup[fold(named)] ?? named
      for spelling in [named] + entry.aliases.prefix(8).map(normal) where !spelling.isEmpty && spelling.count <= 50 {
        if lookup[fold(spelling)] == nil { lookup[fold(spelling)] = preferred }
      }
    }
    guard !lookup.isEmpty else { return text }
    // Scripts written without spaces end a word anywhere.
    let letter = "[[\\p{L}\\p{M}\\p{N}\\p{Pc}]--[\\p{scx=Han}\\p{scx=Hiragana}\\p{scx=Katakana}]]"
    let branches = lookup.keys.sorted { ($1.count, $0) < ($0.count, $1) }.map {
      NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: "'", with: "['’]").replacingOccurrences(of: " ", with: "[\\t\\p{Zs}]+")
    }
    let source = text as NSString
    var out = ""
    var copied = 0
    let pattern = "(?<!\(letter))(?:\(branches.joined(separator: "|")))(?!\(letter))"
    for match in regex(pattern, .caseInsensitive).matches(in: text, range: NSRange(location: 0, length: source.length)) {
      let found = source.substring(with: match.range)
      out += source.substring(with: NSRange(location: copied, length: match.range.location - copied))
      out += lookup[fold(normal(found))] ?? found
      copied = NSMaxRange(match.range)
    }
    return out + source.substring(from: copied)
  }

  private static func normal(_ word: String) -> String { word.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
  private static func fold(_ word: String) -> String { word.lowercased().replacingOccurrences(of: "’", with: "'") }

  /// The entry to add, or why T3's contract would refuse it.
  static func entry(_ term: String, aliases: String, in dictionary: [DictionaryWord]) -> Result<DictionaryWord, Refusal> {
    let term = normal(term)
    let aliases = aliases.split(separator: ",").map { normal(String($0)) }.filter { !$0.isEmpty }
    guard !term.isEmpty else { return .failure(Refusal("Write a word or phrase.")) }
    guard dictionary.count < 100 else { return .failure(Refusal("The dictionary holds 100 entries.")) }
    guard aliases.count <= 8 else { return .failure(Refusal("A word can have 8 misspellings.")) }
    guard ([term] + aliases).allSatisfy({ $0.utf16.count <= 50 }) else { return .failure(Refusal("A word can be 50 characters long.")) }
    var taken = Set(dictionary.flatMap { [$0.term] + $0.aliases }.map(fold))
    for spelling in [term] + aliases where !taken.insert(fold(spelling)).inserted {
      return .failure(Refusal("“\(spelling)” is in the dictionary already."))
    }
    return .success(DictionaryWord(term: term, aliases: aliases))
  }

  struct Refusal: Error, Equatable {
    let reason: String
    init(_ reason: String) { self.reason = reason }
  }
}

nonisolated func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
  // The patterns are written here, and what a person writes into one is escaped.
  try! NSRegularExpression(pattern: pattern, options: options)
}

extension String {
  nonisolated func matches(_ pattern: String) -> Bool { regex(pattern).firstMatch(in: self, range: NSRange(location: 0, length: utf16.count)) != nil }
  nonisolated func replacing(_ pattern: String, with template: String) -> String {
    regex(pattern).stringByReplacingMatches(in: self, range: NSRange(location: 0, length: utf16.count), withTemplate: template)
  }
}
