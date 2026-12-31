import Foundation

/// T3's ranking of search results (packages/shared/src/searchRanking.ts and what builds on it).
/// Lower scores come first.
enum Search {
  /// Lower case, with accents dropped from Latin letters.
  static func fold(_ text: String) -> String {
    let lower = text.lowercased()
    if lower.utf8.allSatisfy({ $0 < 128 }) { return lower }
    return lower.map { character in
      let latin = (character.unicodeScalars.first?.value ?? 0) < 0x250
        || (0x1E00...0x1EFF).contains(character.unicodeScalars.first?.value ?? 0)
      return latin ? String(character).folding(options: .diacriticInsensitive, locale: nil) : String(character)
    }.joined().replacing("ς", with: "σ")
  }

  private static func subsequence(_ value: [Unicode.Scalar], _ query: [Unicode.Scalar], ignoringPosition: Bool) -> Int? {
    var from = 0
    var first = -1
    var previous = -1
    var gaps = 0
    for scalar in query {
      guard from <= value.count, let index = value[from...].firstIndex(of: scalar) else { return nil }
      if first < 0 { first = index }
      if previous >= 0 { gaps += index - previous - 1 }
      previous = index
      from = index + 1
    }
    let span = previous - first + 1 - query.count
    if ignoringPosition { return gaps * 3 + span }
    return first * 2 + gaps * 3 + span + min(64, value.count - query.count)
  }

  /// Where a match of each sort starts counting; nil leaves that sort out.
  struct Bases {
    var exact: Int
    var prefix: Int?
    var boundary: Int?
    var includes: Int?
    var fuzzy: Int?
    var markers: [String] = [" ", "-", "_", "/"]
    var ignoringPosition = false
  }

  /// `value` and `query` are folded already.
  static func score(_ value: String, _ query: String, _ bases: Bases) -> Int? {
    guard !value.isEmpty, !query.isEmpty else { return nil }
    if value == query { return bases.exact }
    let penalty = bases.ignoringPosition ? 0 : min(64, max(0, value.utf16.count - query.utf16.count))
    if let prefix = bases.prefix, value.hasPrefix(query) { return prefix + penalty }
    let text = value as NSString
    let found = text.range(of: query, options: .literal)
    func position(_ index: Int) -> Int { bases.ignoringPosition ? 0 : index * 2 }
    if let boundary = bases.boundary, found.location != NSNotFound {
      var match = found
      while match.location != NSNotFound {
        let before = text.substring(to: match.location)
        if bases.markers.contains(where: before.hasSuffix) { return boundary + position(match.location) + penalty }
        let next = match.location + 1
        match = text.range(of: query, options: .literal, range: NSRange(location: next, length: text.length - next))
      }
    }
    if let includes = bases.includes, found.location != NSNotFound { return includes + position(found.location) + penalty }
    if let fuzzy = bases.fuzzy,
      let extra = subsequence(Array(value.unicodeScalars), Array(query.unicodeScalars), ignoringPosition: bases.ignoringPosition) {
      return fuzzy + extra
    }
    return nil
  }

  // MARK: Models

  struct Model {
    var driver = ""
    var agent = ""
    var name = ""
    var slug = ""
    var shortName = ""
    var subProvider = ""
    var isFavorite = false
  }

  private static func score(_ model: Model, tokens: [String]) -> Int? {
    let name = fold(model.name.trimmingCharacters(in: .whitespaces))
    let short = fold(model.shortName)
    let slug = fold(model.slug)
    let joined = tokens.joined(separator: " ")
    if [name, short, slug].contains(joined) { return -1000 }
    let all = fold([model.name, model.shortName, model.subProvider, model.driver, model.agent].filter { !$0.isEmpty }.joined(separator: " "))
    let fields = [name, short, fold(model.subProvider), fold(model.driver), fold(model.agent), all, slug]
    var total = 0
    for token in tokens {
      var best: Int?
      for (slot, field) in fields.enumerated() where !field.isEmpty {
        let base = slot * 10
        if let hit = score(field, token, Bases(exact: base, prefix: base + 2, boundary: base + 4, includes: base + 6, ignoringPosition: true)) {
          best = hit
          break
        }
      }
      if best == nil, token.count >= 3 {
        for (slot, field) in fields.enumerated() where !field.isEmpty {
          if let extra = subsequence(Array(field.unicodeScalars), Array(token.unicodeScalars), ignoringPosition: true) {
            best = min(best ?? .max, slot * 10 + 100 + extra)
          }
        }
      }
      guard let best else { return nil }
      total += best
    }
    return model.isFavorite ? total - 24 : total
  }

  static func models<T>(_ items: [T], query: String, _ model: (T) -> Model) -> [T] {
    let tokens = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    return items.enumerated().compactMap { index, item -> (Int, Bool, Int, T)? in
      let value = model(item)
      guard let score = tokens.isEmpty ? 0 : score(value, tokens: tokens) else { return nil }
      return (score, value.isFavorite, index, item)
    }.sorted { a, b in a.0 != b.0 ? a.0 < b.0 : a.1 != b.1 ? a.1 : a.2 < b.2 }.map(\.3)
  }

  /// The models an `@` mention means. Every word has to start a word of the model's names, so that
  /// fuzzy hits don't push files out of the menu. A bare `@` or one letter means none.
  static func mentions<T>(_ items: [T], query: String, _ model: (T) -> Model) -> [T] {
    let spaced = fold(query).split(whereSeparator: { ":/ ".contains($0) }).joined(separator: " ")
    let unhyphenated = spaced.split(whereSeparator: { "- ".contains($0) }).joined(separator: " ")
    guard unhyphenated.filter({ $0 != " " }).count >= 2 else { return [] }
    for words in spaced == unhyphenated ? [spaced] : [spaced, unhyphenated] {
      let tokens = words.split(separator: " ")
      let literal = items.filter { item in
        let value = model(item)
        let names = fold([value.name, value.shortName, value.slug, value.subProvider, value.driver, value.agent].joined(separator: " "))
        return tokens.allSatisfy { token in
          names.ranges(of: token).contains { range in
            range.lowerBound == names.startIndex || !(names[names.index(before: range.lowerBound)].isLetter
              || names[names.index(before: range.lowerBound)].isNumber)
          }
        }
      }
      let ranked = models(literal, query: words, model)
      if !ranked.isEmpty { return Array(ranked.prefix(8)) }
    }
    return []
  }

  // MARK: Threads

  /// A title's match: the whole name, its start, the start of a word, then anywhere.
  static func title(_ title: String, _ query: String) -> Int? {
    let value = fold(title)
    if let direct = score(value, query, Bases(exact: 0, prefix: 2, boundary: 4, includes: 6, ignoringPosition: true)) { return direct }
    let words = query.split(separator: " ").map(String.init)
    return words.count > 1 && words.allSatisfy(value.contains) ? 8 : nil
  }
}
