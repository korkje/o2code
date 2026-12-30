import Foundation

public enum MarkdownChunks {
  /// Splits Markdown between top-level blocks, so that a growing answer only changes in its last
  /// chunk. Each chunk reads the same on its own as it does in the whole.
  public static func split(_ text: String) -> [String] {
    var chunks: [String] = []
    var start = text.utf8.startIndex
    var fence: (mark: UInt8, length: Int)?
    var isAfterBlank = false
    var line = start
    let bytes = text.utf8
    while line < bytes.endIndex {
      let end = bytes[line...].firstIndex(of: UInt8(ascii: "\n")) ?? bytes.endIndex
      let content = bytes[line..<end]
      let trimmed = content.drop { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
      let indent = content.count - trimmed.count
      if let open = fence {
        let run = trimmed.prefix { $0 == open.mark }.count
        if indent < 4, run >= open.length, trimmed.dropFirst(run).allSatisfy({ $0 == 0x20 || $0 == 0x0D }) { fence = nil }
        isAfterBlank = false
      } else if trimmed.isEmpty || trimmed.elementsEqual([0x0D]) {
        isAfterBlank = true
      } else {
        // A link definition can serve the whole text, so such a text stays in one piece.
        if trimmed.first == UInt8(ascii: "["), String(Substring(trimmed)).firstMatch(of: /^\[[^\]]+\]:/) != nil { return [text] }
        if isAfterBlank, indent == 0, start < line, startsBlock(trimmed) {
          chunks.append(String(text[start..<line]))
          start = line
        }
        isAfterBlank = false
        if let mark = trimmed.first, mark == UInt8(ascii: "`") || mark == UInt8(ascii: "~") {
          let run = trimmed.prefix { $0 == mark }.count
          if run >= 3 { fence = (mark, run) }
        }
      }
      line = end < bytes.endIndex ? bytes.index(after: end) : end
    }
    if start < bytes.endIndex { chunks.append(String(text[start...])) }
    return chunks
  }

  /// False when the line could continue a list or a quote from before the blank line.
  private static func startsBlock(_ line: Substring.UTF8View) -> Bool {
    guard let first = line.first else { return false }
    if "-*+>".utf8.contains(first) {
      // `**bold**` starts a paragraph; `* item` and `---` may not.
      return first == UInt8(ascii: "*") && line.dropFirst().first == first && line.dropFirst(2).first != first
    }
    let digits = line.prefix { (0x30...0x39).contains($0) }
    if !digits.isEmpty, let next = line.dropFirst(digits.count).first { return next != UInt8(ascii: ".") && next != UInt8(ascii: ")") }
    return digits.isEmpty
  }
}
