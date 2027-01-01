import Foundation
import O2Core
import T3Kit

nonisolated struct Patch: Identifiable {
  let id = UUID()
  var path: String
  var old: String?
  var lines: [Line] = []
  var omitted = false
  var added = 0
  var removed = 0
  /// Set where hiding whitespace left nothing to show.
  var whitespaceOnly = false

  struct Line {
    let text: String
    let before: Int?
    let after: Int?
    /// Shown as unchanged because only its whitespace changed; the host still counts it as added.
    var unchanged = false

    var position: JSON? {
      if unchanged, let after { return ["kind":"added","newLine":.number(Double(after))] }
      return switch (before, after) {
      case let (old?, new?): ["kind":"context","side":"right","oldLine":.number(Double(old)),"newLine":.number(Double(new))]
      case let (old?, nil): ["kind":"deleted","oldLine":.number(Double(old))]
      case let (nil, new?): ["kind":"added","newLine":.number(Double(new))]
      default: nil
      }
    }
  }

  /// The syntax colours of each line, counted from after its sign. Within a hunk each side carries what it
  /// leaves open, such as a comment, on to its own next line.
  func colors() -> [[Syntax.Token]] {
    guard let language = Syntax.Language.of(path: path) else { return [] }
    var old = Syntax.State(), new = Syntax.State()
    return lines.map { line in
      guard line.before != nil || line.after != nil else {
        if line.text.hasPrefix("@@") { (old, new) = (Syntax.State(), Syntax.State()) }
        return []
      }
      let code = String(line.text.dropFirst())
      if line.after == nil { return Syntax.tokens(code, language, state: &old) }
      if line.before != nil { _ = Syntax.tokens(code, language, state: &old) }
      return Syntax.tokens(code, language, state: &new)
    }
  }

  /// Away from the main thread, so a long file shows at once and gets its colours after.
  @concurrent static func paint(_ file: Patch) async -> [[Syntax.Token]] { file.colors() }

  func draft(_ index: Int) -> JSON? { draft(index...index, range: false) }

  /// A comment on the selected lines. Hosts without range comments get it on the last of them.
  func draft(_ selected: ClosedRange<Int>, range: Bool) -> JSON? {
    let commentable = selected.filter { lines.indices.contains($0) && lines[$0].position != nil }
    guard let first = commentable.first, let last = commentable.last, let position = lines[last].position else { return nil }
    return JSON.object(["path": JSON(path), "position": position]).adding([
      "oldPath": JSON(old == path ? nil : old), "startPosition": range && first != last ? lines[first].position ?? .null : .null,
    ])
  }

  /// The rows that already have a thread or a pending comment.
  func marked(threads: [JSON], drafts: [JSON]) -> Set<Int> {
    var before = Set<Int>(), after = Set<Int>()
    for thread in threads where thread.text("path") == path {
      guard let line = thread["line"]?.int else { continue }
      if thread.text("side") == "left" { before.insert(line) } else { after.insert(line) }
    }
    for draft in drafts where draft.text("path") == path {
      if let line = draft["position"]?["newLine"]?.int { after.insert(line) }
      else if let line = draft["position"]?["oldLine"]?.int { before.insert(line) }
    }
    if before.isEmpty && after.isEmpty { return [] }
    return Set(lines.indices.filter { lines[$0].after.map(after.contains) == true || lines[$0].before.map(before.contains) == true })
  }

  static func parse(_ text: String) -> [Patch] {
    var files = [Patch]()
    var file: Patch?
    var left = 0, right = 0
    var hunk = false
    for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let value = String(raw)
      if value.hasPrefix("diff --git ") {
        if let file { files.append(file) }
        let parts = String(value.dropFirst(11)).components(separatedBy: " b/")
        file = Patch(path: parts.last ?? value)
        hunk = false
      } else if value.hasPrefix("@@ ") {
        let numbers = value.split(separator: " ")
        if numbers.count >= 3, let a = Int(numbers[1].dropFirst().prefix(while: \.isNumber)),
          let b = Int(numbers[2].dropFirst().prefix(while: \.isNumber)), a < Int.max / 2, b < Int.max / 2 {
          left = a
          right = b
          hunk = true
        } else { hunk = false }
        file?.lines.append(Line(text: value, before: nil, after: nil))
      } else if hunk, let marker = raw.first, "+- ".contains(marker) {
        let before = marker == "+" ? nil : left
        let after = marker == "-" ? nil : right
        file?.lines.append(Line(text: value, before: before, after: after))
        if before != nil { left += 1 } else { file?.added += 1 }
        if after != nil { right += 1 } else { file?.removed += 1 }
      } else if !hunk && value.hasPrefix("--- ") {
        let path = filename(String(value.dropFirst(4)))
        if file == nil { file = Patch(path: path) }
        if path != "/dev/null" { file?.old = path; file?.path = path }
      } else if !hunk && value.hasPrefix("+++ ") {
        let path = filename(String(value.dropFirst(4)))
        if path != "/dev/null" { file?.path = path }
      } else if value.hasPrefix("rename from ") { file?.old = String(value.dropFirst(12)) }
      else if value.hasPrefix("rename to ") { file?.path = String(value.dropFirst(10)) }
      else if value.hasPrefix("Binary files") || value.hasPrefix("\\ No newline") {
        file?.lines.append(Line(text: value, before: nil, after: nil))
      }
    }
    if let file { files.append(file) }
    return files
  }

  private static func filename(_ input: String) -> String {
    var path = input.trimmingCharacters(in: CharacterSet(charactersIn: "\t\r"))
    if path.hasPrefix("\"") && path.hasSuffix("\"") {
      let bytes = Array(path.dropFirst().dropLast().utf8)
      var result = [UInt8]()
      var i = 0
      while i < bytes.count {
        if bytes[i] == 92 && i + 1 < bytes.count {
          i += 1
          if i + 2 < bytes.count, let octal = UInt8(String(decoding: bytes[i...i+2], as: UTF8.self), radix: 8) {
            result.append(octal)
            i += 3
            continue
          }
          result.append([116:9,110:10,114:13][bytes[i]] ?? bytes[i])
        } else { result.append(bytes[i]) }
        i += 1
      }
      path = String(decoding: result, as: UTF8.self)
    }
    return path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
  }

  @concurrent static func load(session: Session, input: JSON) async throws -> ([Patch], Bool) {
    var request = URLRequest(url: session.server.base.appending(path: "api/pull-requests/diff"))
    request.httpMethod = "POST"
    request.setValue("Bearer \(session.token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("2", forHTTPHeaderField: "x-t3-orchestration-protocol")
    var patch = ""
    var seen = Set<String>()
    var cursor: String?
    var omitted = [JSON]()
    var truncated = false
    repeat {
      try Task.checkCancellation()
      request.httpBody = Data(input.adding(["cursor": JSON(cursor)]).serialized().utf8)
      let (data, response) = try await URLSession.shared.data(for: request)
      let reply = try JSON.parse(data)
      guard (response as? HTTPURLResponse)?.statusCode == 200, let chunk = reply["patch"]?.string else {
        throw ConnectionError.rejected(reply)
      }
      patch += chunk
      omitted += reply.items("omittedFileStats")
      truncated = reply.has("truncated")
      cursor = reply["nextCursor"]?.string
      if let cursor, !seen.insert(cursor).inserted { truncated = true; break }
    } while cursor != nil
    try Task.checkCancellation()
    var files = parse(patch)
    var paths = Set(files.map(\.path))
    for item in omitted where paths.insert(item.text("path")).inserted {
      files.append(Patch(path: item.text("path"), omitted: true, added: item["additions"]?.int ?? 0, removed: item["deletions"]?.int ?? 0))
    }
    return (files, truncated)
  }
}
