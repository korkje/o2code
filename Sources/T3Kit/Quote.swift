import Foundation

/// Part of an answer that a person refers to, as T3 writes it into a message: a link that holds
/// the words and where they stand (packages/shared/src/assistantCitations.ts).
public struct Quote: Equatable, Sendable {
  public static let limit = 8000
  private static let around = 32
  private static let start = "t3-citation://v1/"

  public var environmentId: String
  public var threadId: String
  public var messageId: String
  public var text: String
  /// Offsets in UTF-16 units of the answer as shown, with every run of white space as one space.
  var range: Range<Int>
  var prefix: String
  var suffix: String

  /// Nil when nothing readable is selected, or more than T3 takes.
  public init?(_ range: NSRange, of answer: String, environmentId: String, threadId: String, messageId: String) {
    let answer = answer as NSString
    guard range.length <= Self.limit, NSMaxRange(range) <= answer.length else { return nil }
    let quote = answer.substring(with: range)
    guard !quote.allSatisfy(\.isWhitespace) else { return nil }
    let before = Self.folded(answer.substring(to: range.location))
    let upTo = Self.folded(answer.substring(to: NSMaxRange(range)))
    var start = before.utf16.count
    if before.last == " ", quote.first?.isWhitespace == true { start -= 1 }
    self.environmentId = environmentId
    self.threadId = threadId
    self.messageId = messageId
    text = quote
    self.range = start..<max(start + 1, upTo.utf16.count)
    prefix = Self.end(of: String(upTo.utf16.prefix(start)) ?? before)
    suffix = Self.beginning(of: Self.folded(answer.substring(from: NSMaxRange(range))))
  }

  /// Reads the link again, for showing it.
  public init?(link: String) {
    guard link.hasPrefix(Self.start), let parts = URLComponents(string: link) else { return nil }
    let ids = link.dropFirst(Self.start.count).prefix { $0 != "?" }.split(separator: "/", omittingEmptySubsequences: false).map { String($0).removingPercentEncoding }
    // T3 writes spaces as +, as forms do.
    let fields = Dictionary((parts.percentEncodedQueryItems ?? []).compactMap { item in
      item.value.flatMap { $0.replacing("+", with: " ").removingPercentEncoding }.map { (item.name, $0) }
    }) { first, _ in first }
    guard ids.count == 3, let environment = ids[0], let thread = ids[1], let message = ids[2], let text = fields["text"], !text.isEmpty,
      let start = fields["start"].flatMap(Int.init), let end = fields["end"].flatMap(Int.init), end > start
    else { return nil }
    (environmentId, threadId, messageId, self.text) = (environment, thread, message, text)
    (range, prefix, suffix) = (start..<end, fields["prefix"] ?? "", fields["suffix"] ?? "")
  }

  public var link: String {
    let ids = [environmentId, threadId, messageId].map(Self.encoded).joined(separator: "/")
    let fields = [("text", text), ("start", "\(range.lowerBound)"), ("end", "\(range.upperBound)"), ("prefix", prefix), ("suffix", suffix)]
    return Self.start + ids + "?" + fields.map { "\($0)=\(Self.encoded($1))" }.joined(separator: "&")
  }

  /// T3's citation, as the record of a reply holds it.
  public var citation: JSON {
    [
      "version": 1, "environmentId": .string(environmentId), "threadId": .string(threadId), "messageId": .string(messageId), "text": .string(text),
      "start": .number(Double(range.lowerBound)), "end": .number(Double(range.upperBound)), "prefix": .string(prefix), "suffix": .string(suffix),
    ]
  }

  public var markdown: String { "[Assistant quote](\(link))" }

  /// The start of it, in one line.
  public var label: String {
    let line = Self.folded(text).trimmingCharacters(in: .whitespaces)
    return line.count > 64 ? line.prefix(64) + "…" : line
  }

  private static func folded(_ text: String) -> String { text.replacing(/\s+/, with: " ") }

  private static func end(of text: String) -> String {
    var part = text[...]
    while part.utf16.count > around { part = part.dropFirst() }
    return String(part)
  }

  private static func beginning(of text: String) -> String {
    var part = text.prefix(around)
    while part.utf16.count > around { part = part.dropLast() }
    return String(part)
  }

  private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
  private static func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: plain) ?? "" }
}
