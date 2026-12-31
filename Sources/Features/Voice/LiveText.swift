import Foundation

/// Where dictated words stand in the draft while more of them arrive. What the person writes
/// meanwhile is theirs: it is never changed, and dictated text they change becomes theirs too.
/// Places are counted in UTF-16, as the message box counts them.
nonisolated struct LiveText {
  struct Change: Equatable {
    var range: NSRange
    var text: String
  }

  private struct Part {
    var range: NSRange
    var text: String
  }

  private let language: String
  /// Finished words that still stand as they were written.
  private var parts: [Part] = []
  /// The words still being recognised, which the next result replaces.
  private var guess: Part?
  /// Where the next words go.
  private var place: Int
  /// What was selected at the start, which the first words replace.
  private var selection: NSRange?
  private var replaced: (location: Int, text: String)?
  /// The draft as this last saw it.
  private var seen: String
  /// The person changed the guess, so the rest of that stretch of speech is left out.
  private var isTaken = false
  private(set) var hasWritten = false
  /// The message was sent or emptied after words went into it.
  private(set) var wasCleared = false

  init(draft: String, selection: NSRange, language: String) {
    self.language = language
    seen = draft
    let length = draft.utf16.count
    let selected = NSRange(location: min(selection.location, length), length: min(selection.length, length - min(selection.location, length)))
    // A select-all is usually left over from copying the draft, not a wish to replace it.
    let isAll = selected.length > 0 && selected.length == length
    self.selection = selected.length > 0 && !isAll ? selected : nil
    place = isAll ? length : NSMaxRange(selected)
  }

  /// The change that puts these words in the draft, or nil when there is nothing to do.
  mutating func hear(_ words: String, isFinal: Bool, in draft: String) -> Change? {
    follow(draft)
    if isTaken {
      if isFinal { isTaken = false }
      return nil
    }
    let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
    if words.isEmpty {
      guard let old = guess else { return nil }
      guess = nil
      return write(Change(range: old.range, text: ""))
    }
    let target = guess?.range ?? selection ?? NSRange(location: place, length: 0)
    if let selection, guess == nil { replaced = (selection.location, (seen as NSString).substring(with: selection)) }
    selection = nil
    let text = seen as NSString
    var spaced = Words.spaced(
      words, before: text.substring(to: target.location), after: text.substring(from: NSMaxRange(target)), language: language)
    // A guess keeps the space it was given, also when the person has since typed right after it.
    if guess?.text.hasPrefix(" ") == true, !spaced.hasPrefix(" "), !words.matches("^\\p{P}") { spaced = " " + spaced }
    guess = nil
    let change = write(Change(range: target, text: spaced))
    let part = Part(range: NSRange(location: target.location, length: spaced.utf16.count), text: spaced)
    if isFinal { parts.append(part) } else { guess = part }
    hasWritten = true
    return change
  }

  /// The changes that take out what was dictated, in the order to make them.
  mutating func discard(in draft: String) -> [Change] {
    follow(draft)
    let ours = (parts + [guess].compactMap(\.self)).sorted { $0.range.location > $1.range.location }
    (parts, guess) = ([], nil)
    let changes = ours.map { part in
      // What the selection held comes back where the words that replaced it were.
      write(Change(range: part.range, text: replaced?.location == part.range.location ? replaced!.text : ""))
    }
    replaced = nil
    return changes
  }

  /// The dictated text when it still stands in one piece.
  mutating func dictated(in draft: String) -> (range: NSRange, text: String)? {
    follow(draft)
    let ours = (parts + [guess].compactMap(\.self)).sorted { $0.range.location < $1.range.location }
    guard let first = ours.first, let last = ours.last,
      zip(ours, ours.dropFirst()).allSatisfy({ NSMaxRange($0.range) == $1.range.location })
    else { return nil }
    let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
    return (range, (seen as NSString).substring(with: range))
  }

  /// Puts the cleaned text where the dictated text stands.
  mutating func replace(with words: String, in draft: String) -> Change? {
    guard let dictated = dictated(in: draft) else { return nil }
    let text = seen as NSString
    let spaced = Words.spaced(
      words.trimmingCharacters(in: .whitespacesAndNewlines), before: text.substring(to: dictated.range.location),
      after: text.substring(from: NSMaxRange(dictated.range)), language: language)
    (parts, guess) = ([], nil)
    let change = write(Change(range: dictated.range, text: spaced))
    parts = [Part(range: NSRange(location: dictated.range.location, length: spaced.utf16.count), text: spaced)]
    return change
  }

  private mutating func write(_ change: Change) -> Change {
    let delta = change.text.utf16.count - change.range.length
    let end = NSMaxRange(change.range)
    if place >= end { place += delta }
    for index in parts.indices where parts[index].range.location >= end { parts[index].range.location += delta }
    seen = Self.apply(change, to: seen)
    return change
  }

  /// Moves everything along with what the person changed.
  mutating func follow(_ draft: String) {
    guard draft.utf16.count != seen.utf16.count || !draft.utf16.elementsEqual(seen.utf16) else { return }
    let old = Array(seen.utf16)
    let new = Array(draft.utf16)
    let delta = new.count - old.count
    func moved(_ part: Part) -> Part? {
      let start = part.range.location
      // Whether the text before it or the text after it changed decides which place is tried first.
      let isAfter = Self.map(start, old, new, suffixFirst: false) == start
      for location in isAfter ? [start, start + delta] : [start + delta, start] {
        guard location >= 0, location + part.range.length <= new.count,
          new[location..<location + part.range.length].elementsEqual(part.text.utf16)
        else { continue }
        return Part(range: NSRange(location: location, length: part.range.length), text: part.text)
      }
      return nil
    }
    parts = parts.compactMap(moved)
    if let current = guess {
      guess = moved(current)
      if guess == nil { isTaken = true }
    }
    // The edit's place is unclear in repeated text, so the words go after it either way.
    place = max(Self.map(place, old, new, suffixFirst: false), Self.map(place, old, new, suffixFirst: true))
    selection = nil
    replaced = nil
    seen = draft
    if draft.isEmpty && hasWritten { wasCleared = true }
  }

  /// Where a place in `old` lands in `new`, after anything inserted at it (controller.ts, mapPosition).
  private static func map(_ position: Int, _ old: [UInt16], _ new: [UInt16], suffixFirst: Bool) -> Int {
    let shared = min(old.count, new.count)
    var prefix = 0
    var suffix = 0
    func scanSuffix(_ limit: Int) {
      while suffix < limit && old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
      if suffix > 0 && UTF16.isTrailSurrogate(old[old.count - suffix]) { suffix -= 1 }
    }
    if suffixFirst { scanSuffix(shared) }
    while prefix < shared - suffix && old[prefix] == new[prefix] { prefix += 1 }
    if prefix > 0 && UTF16.isLeadSurrogate(old[prefix - 1]) { prefix -= 1 }
    if !suffixFirst { scanSuffix(shared - prefix) }
    if position < prefix { return position }
    if position >= old.count - suffix { return position + new.count - old.count }
    return new.count - suffix
  }

  static func apply(_ change: Change, to text: String) -> String {
    (text as NSString).replacingCharacters(in: change.range, with: change.text)
  }

  /// Where the person's selection belongs after a change. A caret at the end of the dictated words
  /// stays at their end.
  static func selection(_ selection: NSRange, after change: Change) -> NSRange {
    func moved(_ position: Int) -> Int {
      let end = NSMaxRange(change.range)
      if position >= end { return position + change.text.utf16.count - change.range.length }
      return position <= change.range.location ? position : min(position, change.range.location + change.text.utf16.count)
    }
    let start = moved(selection.location)
    return NSRange(location: start, length: max(0, moved(NSMaxRange(selection)) - start))
  }
}
