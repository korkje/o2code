import Foundation
import O2Core
import T3Kit

/// Putting a sent message back in the box: prompt history, "edit from here" and queued messages.
enum Recall {
  struct Reference {
    var range: Range<String.Index>
    var kind: String
    var id: String
    var label: String
  }

  /// The `t3-context` links of a message. Those in a closed code fence are just text.
  static func references(in text: String) -> [Reference] {
    guard text.contains("](t3-context:") else { return [] }
    let fences = text.matches(of: /(?m)^ {0,3}(```+|~~~+)[^\n]*\n(?:[\s\S]*?\n)?? {0,3}\1[ \t]*$/).map(\.range)
    let link = /!?\[([^\[\]\n]{0,512})\]\(t3-context:\/\/v1\/([a-z][a-z0-9\-]{0,39})\/([a-zA-Z0-9_\-]{1,128})\)/
    return text.matches(of: link).compactMap { match in
      if fences.contains(where: { $0.overlaps(match.range) }) { return nil }
      return Reference(range: match.range, kind: String(match.2), id: String(match.3),
        label: Message.label(String(match.1), fallback: String(match.2)))
    }
  }

  private static let pattern = try! NSRegularExpression(
    pattern: #"!?\[([^\[\]\n]{0,512})\]\(t3-context://v1/([a-z][a-z0-9-]{0,39})/([a-zA-Z0-9_-]{1,128})\)|\[((?:\\.|[^\]\\\n])*)\]\((t3-citation://v1/[^\s()]+)\)"#)

  /// A reference as it stands in the message box. `key` is that of its `DraftContext`.
  struct Mark {
    var range: NSRange
    var label: NSRange
    var kind: String
    var key: String
  }

  /// Every reference in the box, also in code, where it is no less attached.
  static func marks(in text: NSString) -> [Mark] {
    guard text.range(of: "](t3-").location != NSNotFound else { return [] }
    return pattern.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map { match in
      if match.range(at: 2).location == NSNotFound {
        return Mark(range: match.range, label: match.range(at: 4), kind: "quote", key: text.substring(with: match.range(at: 5)))
      }
      return Mark(range: match.range, label: match.range(at: 1), kind: text.substring(with: match.range(at: 2)), key: text.substring(with: match.range(at: 3)))
    }
  }

  /// Where each reference first stands, by its key.
  static func places(in text: String) -> [String: Int] {
    Dictionary(marks(in: text as NSString).map { ($0.key, $0.range.location) }, uniquingKeysWith: min)
  }

  /// Takes a link out of the text with one of the spaces around it.
  static func remove(_ range: Range<String.Index>, from text: inout String) {
    var (start, end) = (range.lowerBound, range.upperBound)
    if end < text.endIndex, text[end] == " " { end = text.index(after: end) }
    else if start > text.startIndex, text[text.index(before: start)] == " " { start = text.index(before: start) }
    text.removeSubrange(start..<end)
  }

  /// The text a person typed, from what was sent. Only mentions of threads and machines stay.
  static func prompt(_ sent: String) -> String {
    var text = Message.trimmed(sent)
    if text.hasPrefix("Ultrathink:\n") { text.removeFirst("Ultrathink:\n".count) }
    text = withoutAppendedContext(text)
    for reference in references(in: text).reversed() where !["thread", "environment"].contains(reference.kind) {
      remove(reference.range, from: &text)
    }
    text = Message.trimmed(text)
    return text == Message.attachmentsOnly || text.hasPrefix("PLEASE IMPLEMENT THIS PLAN:\n") ? "" : text
  }

  /// Older versions of T3 appended blocks of context after the message.
  private static func withoutAppendedContext(_ text: String) -> String {
    var text = Substring(text)
    search: while true {
      for tag in ["terminal_context", "element_context", "preview_annotation", "review_comment"] where text.hasSuffix("</\(tag)>") {
        let closed = text.dropLast(tag.count + 3)
        guard let open = closed.ranges(of: "<\(tag)").last(where: {
          $0.lowerBound == text.startIndex || closed[closed.index(before: $0.lowerBound)] == "\n"
        }) else { continue }
        text = text[..<open.lowerBound]
        while text.last?.isWhitespace == true { text = text.dropLast() }
        continue search
      }
      return String(text)
    }
  }

  /// What the arrow keys walk through, oldest first.
  static func entries(_ sent: [String]) -> [String] {
    sent.map(prompt).reduce(into: []) { entries, prompt in
      if !prompt.isEmpty && entries.last != prompt { entries.append(prompt) }
    }
  }

  enum Step: Equatable {
    case recall(Int), clear, stay
  }

  /// One press of an arrow. `active` is the entry in the box, and nil once the person changed it.
  static func step(older: Bool, count: Int, active: Int?, isEmpty: Bool) -> Step {
    if older {
      guard active != nil || isEmpty else { return .stay }
      let next = active.map { $0 - 1 } ?? count - 1
      return next >= 0 ? .recall(next) : .stay
    }
    guard let active else { return .stay }
    return active + 1 < count ? .recall(active + 1) : .clear
  }

  // MARK: Chips

  struct Restored {
    var text = ""
    var contexts: [DraftContext] = []
  }

  /// What the references of a message stand for. A quote says all it needs in its link; others need
  /// the message's records. Those without one go when `removingUnknown`, and stay otherwise.
  static func restore(_ source: String, records: [JSON] = [], removingUnknown: Bool) -> Restored {
    var found: [(Range<String.Index>, DraftContext?)] = references(in: source).map { reference in
      let record = records.first { $0["contextId"]?.string == reference.id }
      return (reference.range, record.flatMap(DraftContext.init(record:)))
    }
    for match in source.matches(of: /\[(?:\\.|[^\]\\\n])*\]\((t3-citation:\/\/v1\/[^\s()]+)\)/) {
      guard let quote = Quote(link: String(match.1)) else { continue }
      found.append((match.range, DraftContext(id: Message.contextId("quote_" + String(match.1)), kind: "quote", label: quote.label,
        fields: ["link": JSON(String(source[match.range]))])))
    }
    var result = Restored()
    var start = source.startIndex
    var output = ""
    for (range, context) in found.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
      guard range.lowerBound >= start else { continue }
      if context == nil && !removingUnknown { continue }
      output += source[start..<range.lowerBound]
      start = range.upperBound
      if let context {
        output += context.inBox
        if !result.contexts.contains(where: { $0.key == context.key }) { result.contexts.append(context) }
        continue
      }
      if start < source.endIndex, source[start] == " ", output.isEmpty || output.last?.isWhitespace == true {
        start = source.index(after: start)
      } else if output.last == " ", start == source.endIndex || source[start] == " " || source[start] == "\n" {
        output.removeLast()
      }
    }
    output += source[start...]
    result.text = Message.trimmed(output)
    // Pictures sent without words stood above an empty box.
    var words = result.text
    for reference in references(in: words).reversed() where DraftContext.onShelf(reference.kind) { remove(reference.range, from: &words) }
    if words.allSatisfy(\.isWhitespace) { result.text = "" }
    return result
  }
}
