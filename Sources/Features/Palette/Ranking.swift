import Foundation

/// How well something fits what was typed. Every word has to be found somewhere.
nonisolated struct Ranking {
  private let words: [String]
  private let whole: String

  init(_ query: String) {
    whole = Self.folded(query).trimmingCharacters(in: .whitespaces)
    words = whole.split(separator: " ").map(String.init)
  }

  var isEmpty: Bool { words.isEmpty }

  /// Nil when a word is missing. `more` is searched too but counts for less.
  func score(_ title: String, more: [String] = []) -> Double? {
    let title = Self.folded(title)
    let more = more.map(Self.folded)
    var sum = 0.0
    for word in words {
      if let best = Self.score(word, in: title) {
        sum += best
      } else if let best = more.compactMap({ Self.score(word, in: $0) }).max() {
        sum += best * 0.3
      } else {
        return nil
      }
    }
    if title == whole { sum += 100 } else if title.hasPrefix(whole) { sum += 40 } else if words.count > 1, title.contains(whole) { sum += 20 }
    // Among equals the shorter title is the closer match.
    return sum / Double(max(words.count, 1)) - Double(min(title.count, 200)) / 100
  }

  private static func score(_ word: String, in text: String) -> Double? {
    guard let first = text.range(of: word) else { return nil }
    var place = first
    while true {
      if place.lowerBound == text.startIndex { return 60 }
      if !text[text.index(before: place.lowerBound)].isLetter, !text[text.index(before: place.lowerBound)].isNumber { return 45 }
      guard let next = text.range(of: word, range: text.index(after: place.lowerBound)..<text.endIndex) else { return 15 }
      place = next
    }
  }

  static func folded(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
}
