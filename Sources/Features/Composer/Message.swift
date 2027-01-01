import Foundation
import O2Core
import T3Kit

/// How a draft becomes a message, ported from T3's shared code.
enum Message {
  static let limit = 120_000
  static let contextLimit = 200
  /// The agent needs words to start a turn; this stands in when there are only files.
  static let attachmentsOnly =
    "[User attached one or more files without additional text. Respond using the conversation context and the attached files.]"

  static func asFile(_ paste: String, remaining: Int) -> Bool {
    paste.utf8.count >= 32 * 1024 || paste.utf16.count > remaining
  }

  static func label(_ text: String, fallback: String) -> String { DraftContext.label(text, fallback: fallback) }
  static func contextId(_ producer: String) -> String { DraftContext.contextId(producer) }

  /// A file or folder mention, as `serializeComposerFileLink` writes it.
  static func fileLink(_ path: String) -> String {
    let name = path.split(whereSeparator: { "/\\".contains($0) }).last.map(String.init) ?? ""
    let label = name.map { c in
      c == "[" ? "&#91;" : c == "]" ? "&#93;" : ("\\*_~&\u{60}<".contains(c) ? "\\" : "") + String(c)
    }.joined()
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*';,/=:@+$")
    let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    let rooted = path.firstMatch(of: /^(?:[a-zA-Z]:[\\\/]|[\\\/])/) != nil
    let looksLikeScheme = path.firstMatch(of: /^[a-zA-Z][a-zA-Z0-9+.\-]*:/) != nil
    let prefix = !path.isEmpty && !rooted && (looksLikeScheme || !path.contains("/") && !path.contains(".")) ? "./" : ""
    return "[\(label)](\(prefix)\(encoded))"
  }

  /// The draft with each chip's reference where the chip stands, and the records of those that have one.
  static func compose(_ draft: String, contexts: [DraftContext], offsets: [String: Int]) -> (String, JSON?) {
    let text = NSMutableString(string: draft)
    let length = draft.utf16.count
    let ordered = contexts.enumerated().sorted {
      (offsets[$0.element.id] ?? length, $0.offset) < (offsets[$1.element.id] ?? length, $1.offset)
    }.map(\.element)
    for item in ordered.reversed() {
      let position = min(max(0, offsets[item.id] ?? length), length)
      let spaces = CharacterSet.whitespacesAndNewlines as NSCharacterSet
      let left = position > 0 && !spaces.characterIsMember(text.character(at: position - 1))
      let right = position < text.length && !spaces.characterIsMember(text.character(at: position))
      text.insert((left ? " " : "") + item.reference + (right ? " " : ""), at: position)
    }
    let records = ordered.filter { $0.kind != "quote" }.map(\.record)
    let context: JSON? = records.isEmpty ? nil : ["version": 1, "records": .array(records)]
    return (trimmed(text as String), context)
  }

  static func isSlashCommand(_ text: String) -> Bool { text.firstMatch(of: /^\/[^\s\/]+(?:\s|$)/) != nil }

  /// Outer white space goes, but before further lines the first line keeps its indentation.
  static func trimmed(_ text: String) -> String {
    var value = Substring(text)
    while value.last?.isWhitespace == true { value.removeLast() }
    while let newline = value.firstIndex(where: \.isNewline), value[..<newline].allSatisfy(\.isWhitespace) {
      value = value[value.index(after: newline)...]
    }
    let body = value.drop(while: \.isWhitespace)
    return String(value.contains(where: \.isNewline) && !isSlashCommand(String(body)) ? value : body)
  }

  /// Whether a message sent during a turn waits for it to end. Commands always do, except `/goal`.
  static func queues(_ text: String, hasFiles: Bool, preference: Bool, alternate: Bool) -> Bool {
    let slash = !hasFiles && text.firstMatch(of: /^\/[a-zA-Z0-9_:\-]+(?:\s|$)/) != nil
    return (slash && text.firstMatch(of: /^\/goal(?:\s|$)/) == nil) || preference != alternate
  }

  /// `/side` or `/btw` with what to ask there, or nil when the message is something else.
  static func sideQuestion(_ text: String) -> String? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let match = text.wholeMatch(of: /(?i)\/(?:side|btw(?:[^\S\n]+\/btw)*)(\s[\s\S]*)?/) else { return nil }
    return trimmed(String(match.1 ?? "").trimmingCharacters(in: .whitespaces))
  }

  /// A message as one reads it, with its links as their names and no pictures.
  static func readable(_ text: String) -> String {
    var words = text.hasPrefix("Ultrathink:\n") ? String(text.dropFirst("Ultrathink:\n".count)) : text
    if words == attachmentsOnly { return "Attached files" }
    words = Secrets.readable(words)
    for reference in Recall.references(in: words).reversed() {
      words.replaceSubrange(reference.range, with: reference.kind == "image" ? "" : reference.label)
    }
    words = words.replacing(/\[((?:\\.|[^\]\\\n])*)\]\([^\s()]+(?:\([^\s()]*\)[^\s()]*)*\)/) { match in
      plain(String(match.1))
    }
    return words.replacing(/(^|[\s,(\["'])model:[a-zA-Z][a-zA-Z0-9_\-]*\/([^\s,"']+)/) { "\($0.1)\($0.2)" }
  }

  /// The title a new thread starts with: the words of the message, with chips as their names.
  static func title(_ text: String, images: Int, fileName: String?, labels: [String]) -> String {
    let words = text == attachmentsOnly ? "" : readable(text)
    func normal(_ value: String) -> String {
      value.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
    }
    func short(_ value: String) -> String {
      value.count <= 50 ? value : String(value.prefix(50)).trimmingCharacters(in: .whitespaces) + "..."
    }
    if !normal(words).isEmpty { return short(normal(words)) }
    if images > 0 { return images == 1 ? "Attached image" : "Attached images" }
    if let fileName, !normal(fileName).isEmpty { return short("File: " + normal(fileName)) }
    return labels.map(normal).first { !$0.isEmpty }.map(short) ?? "New thread"
  }

  /// A link's label as it reads.
  static func plain(_ label: String) -> String {
    label.replacing("&#91;", with: "[").replacing("&#93;", with: "]").replacing(/\\([\\\[\]`*_{}()#+\-.!~&<>])/) { String($0.1) }
  }
}

extension DraftContext {
  var cleanLabel: String { Message.label(label, fallback: kind) }
  /// What stands in the message where the chip stands. A quote carries its own link.
  var reference: String {
    if kind == "quote" { return fields["link"]?.string ?? "" }
    return "\(kind == "image" ? "!" : "")[\(cleanLabel)](t3-context://v1/\(kind)/\(id))"
  }
  var record: JSON {
    .object(fields.merging(["version": 1, "label": JSON(cleanLabel), "kind": JSON(kind), "contextId": JSON(id)]) { $1 })
  }

  init?(record: JSON) {
    guard var fields = record.object, let id = fields.removeValue(forKey: "contextId")?.string,
      let kind = fields.removeValue(forKey: "kind")?.string, let label = fields.removeValue(forKey: "label")?.string else { return nil }
    fields["version"] = nil
    self.init(id: id, kind: kind, label: label, fields: fields)
  }
}
