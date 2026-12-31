import Foundation

// T3's rules for links in terminal output (packages/terminal-ghostty/src/links.ts). Offsets are UTF-16.

struct TerminalLink: Equatable {
  enum Kind { case url, path }
  let kind: Kind
  let text: String
  let start: Int
  let end: Int
}

private let word = #"\p{L}\p{M}\p{N}_\u200C\u200D"#
private let firstChar = "[\(word).~@$+\\-]"
private let tokenStart = "(?<![\(word).~@$+\\-/\\\\])"
private let routePart = "(?:\\[{1,2}[\(word).\\-]+\\]{1,2}(?=[\(word)./\\\\\\-])|\\([\(word).\\-]+\\)(?=[/\\\\]))"
private let intercept = "(?:(?:\\(\\.{1,3}\\)){1,9}(?=[\(word)\\-(\\[]))?"
private let pathChar = "(?:[\(word).~@$+\\-#=%]|\(routePart))"
private let lineAndColumn = #"(?::[0-9]+){0,2}"#

private func pattern(_ source: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
  // The patterns are constants, so one that fails to compile is a bug the tests catch.
  try! NSRegularExpression(pattern: source, options: options)
}

private let urlPattern = pattern(
  "https?://(?:[\(word)\\-.~:/?\\#@!\\$&*+,;=%]|\\([^\\s()]*\\)|\\[[^\\s\\[\\]]*\\])+(?<![.,:;!?*])", .caseInsensitive)
private let fileURLPattern = pattern(#"file://[^\s"'`<>()]+(?<![.,:;!?*])"#, .caseInsensitive)
private let pathPattern = pattern(
  "\(tokenStart)(\(intercept)\(routePart)?)(?:(?:[A-Za-z]:|\(firstChar)+)?(?:[/\\\\]\(intercept)\(pathChar)+)+(?:(?<!\\.)|(?<=[/\\\\]\\.{1,2}))"
    + "|\(firstChar)*\\.\\p{L}[\(word)]*(?=:[0-9]|\\([0-9]+[,:)]|[,:]?(?: on)? line [0-9]))\(lineAndColumn)")
private let quotedPattern = pattern(
  "(?<![\(word)])([\"'`])((?:(?!\\1).)*?(?:[/\\\\](?:(?!\\1).)*|\\.\\p{L}[\(word)]*\(lineAndColumn)))\\1(?![\(word)])")
// An unquoted path from a root may hold spaces, up to its file extension.
private let spacedPattern = pattern(
  "\(tokenStart)(?:[A-Za-z]:|~|\\.{1,2})?[/\\\\](?:[^\\s:\"'`<>|]| (?=[\\p{L}\\p{N}(\\[]))+?\\.\\p{L}[\(word)]*(?=\\.?(?:[\\s:,;()\\]]|$))\(lineAndColumn)")
// `(3,7)`, `(3:7)` or `(3)`, or `, line 3`, ` on line 3` and `: line 3`, right after a path.
private let positionAfterPattern = pattern(#"^(?:\(([0-9]+)(?:[,:] ?([0-9]+))?\)|["'`]?[,:]?(?: on)? line ([0-9]+)\b)"#)

/// The links on a line. Matches may overlap; the first one that names a file is the link.
func terminalLinks(_ line: String) -> [TerminalLink] {
  let text = line as NSString
  let whole = NSRange(location: 0, length: text.length)
  func matches(_ regex: NSRegularExpression) -> [NSTextCheckingResult] { regex.matches(in: line, range: whole) }
  func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
    let range = match.range(at: index)
    return range.location == NSNotFound ? nil : text.substring(with: range)
  }

  var links = matches(urlPattern).map { TerminalLink(kind: .url, text: text.substring(with: $0.range), start: $0.range.location, end: NSMaxRange($0.range)) }
  for match in matches(fileURLPattern) {
    var url = text.substring(with: match.range)
    if let position = url.firstMatch(of: /:([0-9]+)(?::([0-9]+))?$/) {
      url.replaceSubrange(position.range, with: "#L\(position.1)" + (position.2.map { "C\($0)" } ?? ""))
    }
    links.append(TerminalLink(kind: .path, text: url, start: match.range.location, end: NSMaxRange(match.range)))
  }
  let urls = links

  func add(_ path: String, at start: Int) {
    let end = start + path.utf16.count
    if urls.contains(where: { start < $0.end && $0.start < end }) { return }
    var found = path
    if path.firstMatch(of: /:[0-9]+$/) == nil {
      let rest = text.substring(from: end)
      if let match = positionAfterPattern.firstMatch(in: rest, range: NSRange(location: 0, length: rest.utf16.count)) {
        func part(_ index: Int) -> String? {
          let range = match.range(at: index)
          return range.location == NSNotFound ? nil : (rest as NSString).substring(with: range)
        }
        if let row = part(1) ?? part(3) { found += ":" + row }
        if let column = part(2) { found += ":" + column }
      }
    }
    links.append(TerminalLink(kind: .path, text: found, start: start, end: end))
  }

  // `pathPattern` already finds a quoted `dir/file` without these characters.
  for match in matches(quotedPattern) {
    guard let path = group(match, 2) else { continue }
    if path.contains(where: { " ,'".contains($0) }) || !path.contains(where: { "/\\".contains($0) }) {
      add(path, at: match.range.location + 1)
    }
  }
  for match in matches(spacedPattern) {
    let path = text.substring(with: match.range)
    if path.contains(" ") { add(path, at: match.range.location) }
  }
  for match in matches(pathPattern) {
    let path = text.substring(with: match.range)
    add(path, at: match.range.location)
    // It may be a tag instead, as in `[ERROR]src/a.ts`.
    if let folder = group(match, 1), !folder.isEmpty {
      add((path as NSString).substring(from: folder.utf16.count), at: match.range.location + folder.utf16.count)
    }
  }
  return links
}

/// A file a link names, on the terminal's machine.
struct FileTarget: Equatable {
  var path: String
  var line: Int?
  var column: Int?

  /// The path with its position, as T3 hands it to an editor.
  var text: String {
    guard let line else { return path }
    return "\(path):\(line)" + (column.map { ":\($0)" } ?? "")
  }
}

private func isWindowsPath(_ path: String) -> Bool { path.firstMatch(of: /^(?:[A-Za-z]:[\\\/]|\\\\)/) != nil }

private func join(_ base: String, _ next: String) -> String {
  let windows = isWindowsPath(base)
  var clean = Substring(base)
  while clean.last == "/" || (windows && clean.last == "\\") { clean = clean.dropLast() }
  return windows ? clean + "\\" + next.replacingOccurrences(of: "/", with: "\\") : clean + "/" + next.drop { $0 == "/" }
}

/// The home folder a working folder sits in, when its path says so.
private func home(of cwd: String) -> String? {
  if let match = cwd.firstMatch(of: /^\/(?:Users|home)\/[^\/]+/) { return String(match.0) }
  if cwd == "/root" || cwd.hasPrefix("/root/") { return "/root" }
  return cwd.firstMatch(of: /^[A-Za-z]:[\\\/]Users[\\\/][^\\\/]+/.ignoresCase()).map { String($0.0) }
}

/// T3's resolvePathLinkTarget: a relative path is from the terminal's folder, `~` from the home folder.
/// A `file:` link carries its position after `#`. Nil for a file on yet another machine.
func fileTarget(_ text: String, cwd: String) -> FileTarget? {
  if text.lowercased().hasPrefix("file:") {
    guard let url = URLComponents(string: text), ["", "localhost"].contains(url.host ?? ""), !url.path.isEmpty else { return nil }
    let position = url.fragment?.firstMatch(of: /^L([0-9]+)(?:C([0-9]+))?/)
    return FileTarget(path: url.path, line: position.flatMap { Int($0.1) }, column: position.flatMap { $0.2.flatMap { Int($0) } })
  }
  var target = FileTarget(path: text)
  if let match = text.firstMatch(of: /:([0-9]+)(?::([0-9]+)|-[0-9]+)?$/) {
    target.path = String(text[..<match.range.lowerBound])
    target.line = Int(match.1).flatMap { $0 > 0 ? $0 : nil }
    target.column = match.2.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
    if target.line == nil { target.column = nil }
  }
  let path = target.path
  if path.hasPrefix("~/") || (isWindowsPath(cwd) && path.hasPrefix("~\\")) {
    if let home = home(of: cwd) { target.path = join(home, String(path.dropFirst(2))) }
  } else if !path.hasPrefix("/") && !isWindowsPath(path) {
    target.path = join(cwd, path.replacing(/^(?:\.\/)+/, with: ""))
  }
  return target
}

/// The physical rows that make up one line, and where a cell of one of them falls in its text.
struct WrappedLine {
  /// Rows from the first of the line, each as its cells' text.
  let rows: [[String]]
  var text: String { rows.map { $0.joined() }.joined() }

  /// The UTF-16 offset of a cell.
  func offset(row: Int, column: Int) -> Int {
    rows[..<row].reduce(0) { $0 + $1.joined().utf16.count } + rows[row].prefix(column).joined().utf16.count
  }

  /// The cells a range of the text covers, one run per row.
  func cells(_ start: Int, _ end: Int) -> [(row: Int, columns: Range<Int>)] {
    var at = 0
    var result = [(row: Int, columns: Range<Int>)]()
    for (row, cells) in rows.enumerated() {
      var first: Int?, last: Int?
      for (column, cell) in cells.enumerated() {
        if at < end && at + cell.utf16.count > start {
          first = first ?? column
          last = column
        }
        at += cell.utf16.count
      }
      if let first, let last { result.append((row, first..<(last + 1))) }
    }
    return result
  }
}

/// The rows of a selection that hold text, counted from the row it starts on. A line of the text
/// spans every row the terminal wrapped it over.
func selectedRows(_ lines: [String], column: Int, width: Int, wrapped: (Int) -> Bool) -> (start: Int, end: Int)? {
  guard let first = lines.firstIndex(where: { !$0.isEmpty }), let last = lines.lastIndex(where: { !$0.isEmpty }) else { return nil }
  var row = 0, start = 0, end = 0
  for (index, line) in lines.enumerated() {
    if index > 0 { row += 1 }
    if index == first { start = row }
    if index == lines.count - 1 {
      // The selection stops inside this line, so its length says how many rows it reaches.
      let from = index == 0 ? column : 0
      if index == last { end = row + max(0, from + line.count - 1) / max(1, width) }
    } else {
      while wrapped(row + 1) { row += 1 }
      if index == last { end = row }
    }
  }
  return (start, end)
}
