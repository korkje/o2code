import Foundation
import T3Kit

/// Where conversations and pending comments sit in a diff, and what can be done with them.
nonisolated extension Patch {
  func row(_ line: Int, left: Bool) -> Int? { lines.firstIndex { (left ? $0.before : $0.after) == line } }

  /// The row a thread is on, when this diff shows its line.
  func row(of thread: JSON) -> Int? {
    guard thread.text("path") == path, let line = thread["line"]?.int else { return nil }
    return row(line, left: thread.text("side") == "left")
  }

  func row(ofDraft draft: JSON) -> Int? {
    guard draft.text("path") == path, let position = draft["position"] else { return nil }
    if position.text("side") != "left", let line = position["newLine"]?.int { return row(line, left: false) }
    return position["oldLine"]?.int.flatMap { row($0, left: true) }
  }

  /// The old-file line a host needs beside the new one, for a comment being edited or drawn.
  func rows(ofDraft draft: JSON) -> ClosedRange<Int>? {
    guard let last = row(ofDraft: draft) else { return nil }
    let start = draft["startPosition"].flatMap { row(ofDraft: ["path": JSON(path), "position": $0]) }
    return min(start ?? last, last)...last
  }

  /// The line's code, without its number or sign.
  func code(_ row: Int) -> String { String(lines[row].text.dropFirst()) }
}

/// One conversation to jump to. `row` is nil when the diff does not show its line.
nonisolated struct Stop: Equatable {
  let thread: String
  let path: String
  let row: Int?

  /// File by file as the diff lists them, and down each file; threads of files not listed come last.
  static func all(_ threads: [JSON], in files: [Patch], placing: Bool) -> [Stop] {
    var stops = [Stop]()
    var listed = Set<String>()
    for file in files {
      let here = threads.filter { $0.text("path") == file.path }
      listed.formUnion(here.map { $0.text("id") })
      stops += here.map { Stop(thread: $0.text("id"), path: file.path, row: placing ? file.row(of: $0) : nil) }
        .enumerated().sorted { ($0.element.row ?? -1, $0.offset) < ($1.element.row ?? -1, $1.offset) }.map(\.element)
    }
    stops += threads.filter { !listed.contains($0.text("id")) }
      .map { Stop(thread: $0.text("id"), path: $0.text("path"), row: nil) }
    return stops
  }

  /// The one after `current`, around again at the end. Without one, the first from the file on screen.
  static func step(_ stops: [Stop], from current: String?, file: String?, in files: [Patch], by direction: Int) -> Stop? {
    guard !stops.isEmpty else { return nil }
    if let index = stops.firstIndex(where: { $0.thread == current }) {
      return stops[(index + direction + stops.count) % stops.count]
    }
    let order = Dictionary(files.enumerated().map { ($1.path, $0) }) { a, _ in a }
    let here = file.flatMap { order[$0] } ?? 0
    if direction > 0 { return stops.first { order[$0.path] ?? files.count >= here } ?? stops.first }
    return stops.last { order[$0.path] ?? files.count <= here } ?? stops.last
  }
}

nonisolated extension Permissions {
  var canReply: Bool { host["review"]?.has("reply") == true && viewer.has("comment") }
  var canCommentOnLines: Bool { host["review"]?.has("inlineComment") == true && viewer.has("comment") }
  /// canResolvePullRequestThread: the host can only narrow what the repository allows.
  func canResolve(_ thread: JSON) -> Bool {
    host["review"]?.has("resolve") == true && viewer.has("resolve") && thread["canResolve"]?.bool != false
  }
}

/// A comment's text, with the changes it suggests taken apart from the words.
nonisolated enum Remark: Equatable {
  case words(String)
  /// The new lines, and on GitLab how far around the commented line they reach.
  case suggestion([String], above: Int? = nil, below: Int? = nil)

  static func parts(_ body: String) -> [Remark] {
    guard body.contains("suggestion") else { return [.words(body)] }
    var parts = [Remark](), tail = [Remark]()
    var words = [Substring](), inside = [String]()
    var open: (fence: Substring, line: Substring, suggestion: (Int?, Int?)?)?
    var folds = 0
    func flush() {
      let text = words.joined(separator: "\n")
      words = []
      if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(.words(text)) }
    }
    for line in body.replacing("\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
      if let current = open {
        let closes = line.wholeMatch(of: /\s*(`{3,}|~{3,})\s*/).map {
          $0.1.first == current.fence.first && $0.1.count >= current.fence.count
        } ?? false
        if let range = current.suggestion {
          if closes {
            let change = Remark.suggestion(inside, above: range.0, below: range.1)
            // Taking a block out of a folded part would break the fold, so it follows the text.
            if folds > 0 { tail.append(change) } else { flush(); parts.append(change) }
            inside = []
            open = nil
          } else { inside.append(String(line)) }
        } else {
          words.append(line)
          if closes { open = nil }
        }
      } else if let match = line.firstMatch(of: /^\s*(`{3,}|~{3,})(.*)$/) {
        let info = match.2.trimmingCharacters(in: .whitespaces)
        if let kind = info.wholeMatch(of: /suggestion(?::-(\d+)\+(\d+))?/) {
          open = (match.1, line, (kind.1.flatMap { Int($0) }, kind.2.flatMap { Int($0) }))
        } else {
          open = (match.1, line, nil)
          words.append(line)
        }
      } else {
        folds += line.matches(of: /(?i)<details\b/).count - line.matches(of: /(?i)<\/details>/).count
        words.append(line)
      }
    }
    // A block never closed is shown as written.
    if let open, open.suggestion != nil { words.append(open.line); words += inside.map { Substring($0) } }
    flush()
    return parts + tail
  }

  /// The rows a suggestion takes the place of. The host names only the last commented line, so a
  /// longer change is shown against the lines above only where its first line is found there.
  static func replaced(_ lines: [String], above: Int?, below: Int?, in file: Patch, row: Int) -> ClosedRange<Int>? {
    guard file.lines.indices.contains(row), let line = file.lines[row].after else { return nil }
    if let above, let below {
      guard let first = file.row(max(1, line - above), left: false), let last = file.row(line + below, left: false) else { return nil }
      return first...last
    }
    if lines.count == 1 { return row...row }
    let opening = lines.first?.trimmingCharacters(in: .whitespaces) ?? ""
    // A lone brace is found anywhere, which says nothing.
    guard opening.count >= 4 else { return nil }
    var index = row
    while index >= 0 && row - index <= lines.count + 5 {
      // A hunk header ends the run of lines that are really next to each other.
      if file.lines[index].before == nil && file.lines[index].after == nil { break }
      if file.lines[index].after != nil, file.code(index).trimmingCharacters(in: .whitespaces) == opening { return index...row }
      index -= 1
    }
    return nil
  }
}
