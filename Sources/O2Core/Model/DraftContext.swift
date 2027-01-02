import Foundation
import T3Kit

/// Something attached to a message, as T3's composer context records (packages/contracts/src/composerContext.ts).
package struct DraftContext: Identifiable, Hashable {
  /// Letters, digits, - and _.
  package var id: String
  /// T3's kind: image, file, terminal, review-comment, mention, thread, response and so on.
  package var kind: String
  /// What the chip in the message box says.
  package var label: String
  /// The other fields of T3's record for this kind.
  package var fields: [String: JSON]

  /// What stands before its name.
  package static func symbol(_ kind: String) -> String {
    switch kind {
    case "image": "photo"
    case "quote": "text.quote"
    case "review-comment": "text.bubble"
    case "thread": "bubble.left"
    case "environment": "desktopcomputer"
    case "terminal": "terminal"
    case "response": "quote.opening"
    case "element", "preview-annotation": "safari"
    default: "doc"
    }
  }

  package init(id: String = UUID().uuidString.lowercased(), kind: String, label: String, fields: [String: JSON] = [:]) {
    self.id = id
    self.kind = kind
    self.label = label
    self.fields = fields
  }
}

extension DraftContext {
  package static func label(_ text: String, fallback: String) -> String {
    let flat = text.split { $0.isWhitespace || "[]\\".contains($0) }.joined(separator: " ")
    var result = ""
    for char in flat {
      if result.utf16.count + char.utf16.count > 200 { break }
      result.append(char)
    }
    result = result.trimmingCharacters(in: .whitespaces)
    return result.isEmpty ? fallback : result
  }

  private static func fnv1a64(_ value: String) -> String {
    let units = Array(value.utf16)
    var forward: UInt32 = 0x811c9dc5
    var reverse: UInt32 = 0x9dc5811c
    for index in units.indices {
      forward = (forward ^ UInt32(units[index])) &* 0x01000193
      reverse = (reverse ^ UInt32(units[units.count - 1 - index])) &* 0x01000193
    }
    return String(format: "%08x%08x", forward, reverse)
  }

  /// An id of the sort T3's records take, the same for the same thing.
  package static func contextId(_ producer: String) -> String {
    func allowed(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "-") }
    if !producer.isEmpty, producer.count <= 128, producer.allSatisfy(allowed) { return producer }
    let slug = producer.split(whereSeparator: { !allowed($0) }).joined(separator: "-")
      .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return (slug.isEmpty ? "ctx" : String(slug.prefix(48))) + "-" + fnv1a64(producer)
  }

  /// Another machine, for the agent to work on.
  package static func machine(_ environment: String, name: String) -> Self {
    Self(id: contextId("env_" + environment), kind: "environment", label: label(name, fallback: "machine"), fields: ["environmentId": JSON(environment)])
  }

  /// Another thread on the same server, for the agent to read.
  package static func thread(_ id: String, title: String, environment: String) -> Self {
    let title = label(title, fallback: "thread")
    return Self(id: contextId("thread_" + id), kind: "thread", label: title,
      fields: ["threadId": JSON(id), "title": JSON(title), "environmentId": JSON(environment)])
  }
}
