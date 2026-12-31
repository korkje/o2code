import Foundation

/// What is read aloud of an answer (T3's readAloud.ts): the prose a person sees, one sentence per
/// line, without link targets, pictures or code blocks. Files and addresses are said as a person
/// would say them.
nonisolated enum Spoken {
  private static let closing = "[\"'”’“)\\]）」』]*(?:[ \\x{00a0}\\x{202f}]*»[\"'”’)\\]]*)?"
  private static let sentenceEnd = "[.!?؟۔।॥…:;。！？：；]\(closing)\\z"

  static func text(_ markdown: String, skipsCode: Bool = true) -> String {
    let source = prepared(markdown)
    guard let parsed = try? AttributedString(
      markdown: source, options: .init(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible))
    else { return source }

    var lines: [String] = []
    // One block at a time: a paragraph, a heading, a code block or a table row.
    var block: Int?
    var cell: Int?
    var cells: [String] = [""]
    var link: (url: URL, label: String)?

    func say(_ words: String) { cells[cells.count - 1] += words }
    func endLink() {
      guard let ended = link else { return }
      link = nil
      say(keys(linked(ended.label, ended.url)))
    }
    func endBlock() {
      endLink()
      let whole = cells.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: ", ")
      cells = [""]
      for line in whole.split(separator: "\n") {
        let words = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !words.isEmpty { lines.append(words.matches(sentenceEnd) ? words : words + ".") }
      }
    }

    for run in parsed.runs {
      guard let components = run.presentationIntent?.components, let inner = components.first else { continue }
      let row = components.first {
        switch $0.kind {
        case .tableRow, .tableHeaderRow: true
        default: false
        }
      }
      let id = (row ?? inner).identity
      if id != block {
        endBlock()
        (block, cell) = (id, nil)
      }
      if row != nil, inner.identity != cell {
        endLink()
        if cell != nil { cells.append("") }
        cell = inner.identity
      }
      var words = String(parsed[run.range].characters)
      if case .codeBlock(let language) = inner.kind {
        // A diagram's source says nothing a listener can follow.
        if !skipsCode && language != "mermaid" { say(words) }
        continue
      }
      let inline = run.inlinePresentationIntent ?? []
      if run.imageURL != nil || inline.contains(.blockHTML) { continue }
      if inline.contains(.inlineHTML) {
        if words.lowercased().matches("^</?br[\\s/>]") { say("\n") }
        continue
      }
      // T3's thread keeps a single line break, so it ends a sentence here too.
      if inline.contains(.lineBreak) || inline.contains(.softBreak) { words = "\n" }
      if let url = run.link {
        if link?.url != url { endLink() }
        link = (url, (link?.label ?? "") + words)
        continue
      }
      endLink()
      if inline.contains(.code) {
        say(keys(file(codePath: words) ?? words))
      } else {
        say(keys(paths(words)))
      }
    }
    endBlock()
    return lines.joined(separator: "\n")
  }

  /// The sentences, for a voice to read one at a time.
  static func sentences(_ text: String) -> [String] {
    let spaced = "[.!?۔।॥]\(closing)"
    let cjk = "[。！？][\"'”’）」』]?[”’）」』]*"
    let arabic = "؟[\"'”’)\\]]?[”’)\\]]*(?:[ \\x{00a0}\\x{202f}]*»[\"'”’)\\]]*)?"
    let source = text as NSString
    var out: [String] = []
    var start = 0
    func take(_ end: Int) {
      let part = source.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespacesAndNewlines)
      if !part.isEmpty {
        out.append(part)
        start = end
      }
    }
    for match in regex("\(spaced)\\s+|(?:\(arabic)|\(cjk))\\s*|\\n").matches(in: text, range: NSRange(location: 0, length: source.length)) {
      take(NSMaxRange(match.range))
    }
    take(source.length)
    return out
  }

  // MARK: Before reading the markdown

  /// Rewrites what the markdown reader doesn't know: GitHub's alerts, footnotes and Codex's citations.
  private static func prepared(_ markdown: String) -> String {
    var text = markdown
    text = text.replacing("(?m)^([ \\t]*>[ \\t]?)\\[!(?:NOTE|TIP|IMPORTANT|WARNING|CAUTION)\\][ \\t]*$", with: "$1")
    text = text.replacing(":codex-followup\\[([^\\]]*)\\]\\{[^}]*\\}", with: "$1")
    text = text.replacing(":codex-file-citation\\{path=\"([^\"]*)\" line_range_start=(\\d+)[^}]*\\}", with: "`$1:$2`")
    text = text.replacing(":codex-file-citation\\{path=\"([^\"]*)\"[^}]*\\}", with: "`$1`")
    return text.contains("[^") ? footnotes(text) : text
  }

  /// Keeps the first note of each name that the answer refers to, where it stands.
  private static func footnotes(_ markdown: String) -> String {
    let lines = markdown.components(separatedBy: "\n")
    let definition = regex("^\\s*\\[\\^([^\\]]+)\\]:\\s?(.*)$")
    func references(_ text: String) -> [String] {
      regex("\\[\\^([^\\]]+)\\]").matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
        .map { (text as NSString).substring(with: $0.range(at: 1)).lowercased() }
    }
    var body: [(line: String, note: Int?)] = []
    var notes: [(name: String, text: String)] = []
    for line in lines {
      if let match = definition.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) {
        notes.append(((line as NSString).substring(with: match.range(at: 1)).lowercased(), (line as NSString).substring(with: match.range(at: 2))))
        body.append(("", notes.count - 1))
      } else if let last = body.last?.note, line.hasPrefix("    ") {
        notes[last].text += "\n" + line.trimmingCharacters(in: .whitespaces)
      } else {
        body.append((line, nil))
      }
    }
    var first: [String: Int] = [:]
    for (index, note) in notes.enumerated() where first[note.name] == nil { first[note.name] = index }
    var wanted = references(body.filter { $0.note == nil }.map(\.line).joined(separator: "\n"))
    var shown: Set<Int> = []
    var next = 0
    while next < wanted.count {
      if let index = first[wanted[next]], shown.insert(index).inserted { wanted += references(notes[index].text) }
      next += 1
    }
    return body.map { line, note in
      guard let note else { return line }
      return shown.contains(note) ? "\n" + notes[note].text + "\n" : ""
    }
    .joined(separator: "\n")
    .replacing("\\[\\^[^\\]]+\\]", with: "")
  }

  // MARK: Words for what is not written as words

  private static let keyNames: [Character: String] = [
    "⌘": "Command", "⌥": "Option", "⇧": "Shift", "⌃": "Control", "⎋": "Escape", "⏎": "Return", "↵": "Return", "↩": "Return",
    "⌤": "Enter", "⌫": "Delete", "⌦": "Forward Delete", "⇥": "Tab", "⇪": "Caps Lock", "⇞": "Page Up", "⇟": "Page Down",
    "↑": "Up", "↓": "Down", "←": "Left", "→": "Right",
  ]

  /// Shortcuts as key names. An arrow is a key only after a modifier.
  private static func keys(_ text: String) -> String {
    var out = text
    let found = regex("[⌘⌥⇧⌃]+[↑↓←→]?|[⎋⏎↵⌤⌫⌦⇥⇪⇞⇟↩]").matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
    for match in found.reversed() {
      guard let range = Range(match.range, in: out) else { continue }
      var said = out[range].compactMap { keyNames[$0] }.joined(separator: " ")
      if range.upperBound < out.endIndex, out[range.upperBound].isLetter || out[range.upperBound].isNumber { said += " " }
      out.replaceSubrange(range, with: said)
    }
    return out
  }

  /// A path with its lines, as `name`, `name line 4` or `name lines 4 to 9`.
  private static func file(_ reference: String) -> String? {
    var path = reference.removingPercentEncoding ?? reference
    var lines: [String] = []
    let position = regex("(?::(\\d+)(?:-(\\d+)|:\\d+)?|#L(\\d+)(?:C\\d+)?(?:-L?(\\d+)(?:C\\d+)?)?)$")
    let text = path as NSString
    if let match = position.firstMatch(in: path, range: NSRange(location: 0, length: text.length)) {
      lines = (1..<match.numberOfRanges).compactMap { match.range(at: $0).location == NSNotFound ? nil : text.substring(with: match.range(at: $0)) }
      path = text.substring(to: match.range.location)
    }
    guard let name = path.split(separator: "/").last.map(String.init), !name.isEmpty else { return nil }
    switch lines.count {
    case 0: return name
    case 1: return "\(name) line \(lines[0])"
    default: return "\(name) lines \(lines[0]) to \(lines[1])"
    }
  }

  /// Inline code that the thread shows as a file.
  private static func file(codePath code: String) -> String? {
    let code = code.trimmingCharacters(in: .whitespaces)
    guard !code.isEmpty, !code.matches("[\\s<>`*?]|://|…|\\.\\.\\.") else { return nil }
    let position = "(?::\\d+(?:-\\d+|:\\d+)?|#L\\d+(?:-L?\\d+)?)$"
    let hasPosition = code.matches(position)
    let path = code.replacing(position, with: "")
    guard !path.contains("#"), hasPosition || path.contains("/") else { return nil }
    // A host and port is not a file and a line.
    if !path.contains("/"), path.matches("^(?:localhost|[0-9.]+|[\\w.-]+\\.(?:com|net|org|io|dev|ai|app|codes))$") { return nil }
    let isRooted = path.matches("^(?:/|\\./|\\.\\./|~/)")
    guard isRooted || path.matches("(?:^|/)[^/]*\\.[A-Za-z][A-Za-z0-9]*$|(?:^|/)\\.[^/]+$") else { return nil }
    return file(code)
  }

  /// Full paths in prose, which the thread shows as files.
  private static func paths(_ text: String) -> String {
    var out = text
    let pattern = "(?<![\\w/.~-])/(?:Users|home|root|tmp|var|private|opt|etc|usr|srv|mnt|workspace|Volumes)/[^\\s\"'`<>()\\[\\]]+?"
      + "(?:#L\\d+(?:-L?\\d+)?)?(?=[.,;:!?]*(?:\\s|$)|[\"'`<>()\\[\\]])"
    for match in regex(pattern).matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).reversed() {
      guard let range = Range(match.range, in: out), let said = file(String(out[range])) else { continue }
      out.replaceSubrange(range, with: said)
    }
    return out
  }

  private static func linked(_ label: String, _ url: URL) -> String {
    let href = url.absoluteString
    let scheme = url.scheme?.lowercased()
    if scheme == "http" || scheme == "https" {
      // A bare address runs on into Chinese or Arabic punctuation, which belongs to the sentence.
      let end = label.firstIndex { "。，！？：；؟،؛".contains($0) } ?? label.endIndex
      let bare = String(label[..<end])
      let shown = [bare, "http://" + bare, "https://" + bare]
      let decoded = (href.removingPercentEncoding ?? href)
      guard shown.contains(href) || shown.contains(decoded) || decoded.hasPrefix(shown[0]) else { return label }
      return address(bare) + label[end...]
    }
    if scheme == nil || scheme == "file" {
      // A label that only names the file is read as the file, with its lines.
      let path = href.replacing("#L.*$|:\\d+(?:-\\d+|:\\d+)?$", with: "").removingPercentEncoding ?? href
      let name = label.replacing("(?::\\d+(?:-\\d+|:\\d+)?|#L\\d+(?:-L?\\d+)?)$", with: "")
      if path == name || path.hasSuffix("/" + name), name.contains(".") { return file(href) ?? label }
    }
    return label
  }

  /// A web address as words: a place on a code host, a short address, or else its host.
  private static func address(_ text: String) -> String {
    let pattern = regex("^https?://(?:[^@/?#]*@)?(\\[[0-9a-f.]*:[0-9a-f:.]*\\]|[^/?#:\\[\\]]+)(?::\\d*)?(/[^?#]*)?([?#].*)?$", .caseInsensitive)
    let source = text as NSString
    guard let match = pattern.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return text }
    func group(_ index: Int) -> String { match.range(at: index).location == NSNotFound ? "" : source.substring(with: match.range(at: index)) }
    let host = group(1).lowercased().replacing("^www\\.", with: "")
    let path = group(2).split(separator: "/").map(String.init)
    func decoded(_ part: String) -> String { (part.removingPercentEncoding ?? part).replacing("\\p{Cc}+", with: " ") }
    let site = host == "github.com" ? "GitHub" : host == "gitlab.com" ? "GitLab" : nil
    if let site, !path.isEmpty {
      // GitLab nests groups, and puts `-` between a project and its pages.
      let dash = site == "GitLab" ? path.firstIndex(of: "-") ?? 0 : 0
      let project = dash > 0 ? Array(path[..<dash]) : site == "GitLab" ? path : Array(path.prefix(2))
      let rest = Array(path.dropFirst(dash > 0 ? dash + 1 : project.count))
      let repository = project.last ?? ""
      if rest.count > 1 {
        switch rest[0] {
        case "pull": return "\(repository) pull request \(rest[1])"
        case "merge_requests": return "\(repository) merge request \(rest[1])"
        case "issues": return "\(repository) issue \(rest[1])"
        case "commit": return "\(repository) commit \(rest[1].prefix(7))"
        case "blob" where rest.count > 2: return "\(decoded(rest[rest.count - 1])) in \(repository)"
        default: break
        }
      }
      return "\(repository) on \(site)"
    }
    guard group(3).isEmpty, path.count == 1, "\(host)/\(path[0])".count <= 32 else { return host }
    return "\(host)/\(decoded(path[0]))"
  }
}
