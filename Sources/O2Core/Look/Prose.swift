import Foundation

/// GitHub's Markdown, with the HTML that people and bots put in it, as blocks to draw.
package nonisolated enum Prose {
  package indirect enum Block: Hashable, Sendable {
    case paragraph(AttributedString)
    case heading(Int, AttributedString)
    case code(String)
    /// The first row is the header.
    case table([[AttributedString]])
    case item(marker: String, depth: Int, AttributedString)
    case quote([Block])
    case details(String, [Block])
    /// A picture the host keeps, which the server can read for us.
    case picture(URL, String)
    case rule
  }

  /// `base` is the repository's web page, so that `#12` can be followed.
  package static func blocks(_ source: String, base: URL? = nil) -> [Block] {
    var code = [String]()
    let text = protect(source.replacingOccurrences(of: "\r\n", with: "\n"), into: &code)
      .replacing(/<!--[\s\S]*?(?:-->|$)/, with: "")
    return sections(text, code: code, base: base)
  }

  /// Only the host's own attachments are loaded. Any other picture stays a link, since loading it
  /// would tell its owner that it was read.
  static func isHostMedia(_ url: URL) -> Bool {
    guard url.scheme == "https" else { return false }
    switch url.host() {
    case "raw.githubusercontent.com": return true
    case "github.com":
      let path = url.path()
      return path.wholeMatch(of: /\/user-attachments\/assets\/[\w-]+/) != nil || path.wholeMatch(of: /\/[^\/]+\/[^\/]+\/assets\/\d+\/[\w-]+/) != nil
    default: return false
    }
  }

  // MARK: Code stays as written

  private static func protect(_ source: String, into code: inout [String]) -> String {
    var fence: Substring?
    var lines = [String]()
    func keep(_ text: some StringProtocol) -> String {
      code.append(String(text))
      return "\u{E000}\(code.count - 1)\u{E001}"
    }
    for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
      let prefix = line.prefix { " \t>".contains($0) }
      let rest = line[prefix.endIndex...]
      if let open = fence {
        if rest.hasPrefix(open), rest.allSatisfy({ $0 == open.first || $0 == " " }) {
          fence = nil
          lines.append(String(line))
        } else {
          lines.append(rest.isEmpty ? String(line) : prefix + keep(rest))
        }
      } else if let match = rest.prefixMatch(of: /(?:[-*+] |\d{1,9}[.)] )?(```+|~~~+)[^`]*/), match.range.upperBound == rest.endIndex {
        fence = match.1
        lines.append(String(line))
      } else if line.contains("`") {
        lines.append(String(line).replacing(/(`+)([^`]|[^`].*?[^`])\1(?!`)/) { keep($0.0) })
      } else {
        lines.append(String(line))
      }
    }
    return lines.joined(separator: "\n")
  }

  private static func restore(_ text: String, _ code: [String]) -> String {
    text.replacing(/\x{E000}(\d+)\x{E001}/) { match in Int(match.1).flatMap { code.indices.contains($0) ? code[$0] : nil } ?? "" }
  }

  // MARK: Folded sections

  private static func sections(_ text: String, code: [String], base: URL?) -> [Block] {
    guard let open = text.firstMatch(of: /<details\b[^>]*>/.ignoresCase()) else { return markdown(text, code: code, base: base) }
    var depth = 1
    var end = text.endIndex..<text.endIndex
    for match in text[open.range.upperBound...].matches(of: /<(\/?)details\b[^>]*>/.ignoresCase()) {
      depth += match.1.isEmpty ? 1 : -1
      if depth == 0 {
        end = match.range
        break
      }
    }
    var body = String(text[open.range.upperBound..<end.lowerBound])
    var summary = "Details"
    if let match = body.firstMatch(of: /<summary\b[^>]*>([\s\S]*?)<\/summary>/.ignoresCase()) {
      let inline = restore(markdownFromHTML(String(match.1)), code).replacing(/\s+/, with: " ")
      let plain = attributed(inline, inlineOnly: true).map { String($0.characters) } ?? inline
      if !plain.trimmingCharacters(in: .whitespaces).isEmpty { summary = plain.trimmingCharacters(in: .whitespaces) }
      body.removeSubrange(match.range)
    }
    return markdown(String(text[..<open.range.lowerBound]), code: code, base: base)
      + [.details(summary, sections(body, code: code, base: base))]
      + sections(String(text[end.upperBound...]), code: code, base: base)
  }

  // MARK: HTML as Markdown

  private static func attribute(_ name: String, in tag: Substring) -> String? {
    guard let pattern = try? Regex("\\s\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))").ignoresCase(),
      let match = tag.firstMatch(of: pattern) else { return nil }
    let value = match.output.dropFirst().lazy.compactMap(\.substring).first.map(String.init)
    return value?.replacingOccurrences(of: "&amp;", with: "&")
  }

  private static func markdownFromHTML(_ source: String) -> String {
    guard source.contains("<") else { return source }
    // An indented line of HTML would otherwise turn into code.
    var text = source.replacing(/(?m)^[ \t]+(?=<\/?[a-zA-Z])/, with: "")
    text = text.replacing(/<table\b[^>]*>([\s\S]*?)<\/table>/.ignoresCase()) { table(String($0.1)) }
    text = text.replacing(/<img\b[^>]*>/.ignoresCase()) { match in
      let alt = (attribute("alt", in: match.0) ?? "").replacing(/[\[\]\n]/, with: " ")
      guard let source = attribute("src", in: match.0) else { return alt }
      return "![\(alt)](<\(source)>)"
    }
    text = text.replacing(/<video\b[^>]*>(?:[\s\S]*?<\/video>)?/.ignoresCase()) { match in
      attribute("src", in: match.0).map { "[Video](<\($0)>)" } ?? ""
    }
    text = text.replacing(/<source\b[^>]*>|<\/?picture\b[^>]*>/.ignoresCase(), with: "")
    text = text.replacing(/<a\b[^>]*>([\s\S]*?)<\/a>/.ignoresCase()) { match in
      let label = String(match.1).replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
      guard let target = attribute("href", in: match.0.prefix { $0 != ">" }) else { return label }
      return label.isEmpty ? "" : "[\(label)](<\(target)>)"
    }
    text = text.replacing(/<h([1-6])\b[^>]*>([\s\S]*?)<\/h[1-6]>/.ignoresCase()) { match in
      "\n\n" + String(repeating: "#", count: Int(match.1) ?? 3) + " " + String(match.2).replacing(/\s+/, with: " ") + "\n\n"
    }
    // A heading around a folded section loses its other half to the split.
    text = text.replacing(/<\/?h[1-6]\b[^>]*>/.ignoresCase(), with: "\n\n")
    text = text.replacing(/<\/?(?:b|strong)\b[^>]*>/.ignoresCase(), with: "**")
    text = text.replacing(/<\/?(?:i|em)\b[^>]*>/.ignoresCase(), with: "*")
    text = text.replacing(/<\/?(?:code|kbd|tt)\b[^>]*>/.ignoresCase(), with: "`")
    text = text.replacing(/<\/?(?:del|strike|s)\b[^>]*>/.ignoresCase(), with: "~~")
    text = text.replacing(/<br\s*\/?>[ \t]*\n?/.ignoresCase(), with: "\\\n")
    text = text.replacing(/<hr\b[^>]*>/.ignoresCase(), with: "\n\n---\n\n")
    text = text.replacing(/<li\b[^>]*>\s*/.ignoresCase(), with: "\n- ")
    text = text.replacing(/<\/?(?:p|div|ul|ol|blockquote|section|center|tbody|thead|tr|figure|figcaption|dl|dt|dd|pre|details)\b[^>]*>/.ignoresCase(), with: "\n\n")
    return text.replacing(/<\/?(?:li|summary|span|sup|sub|ins|u|font|small|big|mark|samp|var|q|abbr|cite|td|th|relative-time)\b[^>]*>/.ignoresCase(), with: "")
  }

  private static func table(_ body: String) -> String {
    var rows = [[String]]()
    for row in body.matches(of: /<tr\b[^>]*>([\s\S]*?)<\/tr>/.ignoresCase()) {
      rows.append(String(row.1).matches(of: /<t[hd]\b[^>]*>([\s\S]*?)<\/t[hd]>/.ignoresCase()).map { cell in
        markdownFromHTML(String(cell.1)).replacing(/\\?\s*\n\s*/, with: " ").replacingOccurrences(of: "|", with: "\\|").trimmingCharacters(in: .whitespaces)
      })
    }
    let columns = rows.map(\.count).max() ?? 0
    guard columns > 0 else { return "" }
    var lines = rows.map { "| " + ($0 + Array(repeating: " ", count: columns - $0.count)).joined(separator: " | ") + " |" }
    lines.insert("|" + String(repeating: " --- |", count: columns), at: 1)
    return "\n\n" + lines.joined(separator: "\n") + "\n\n"
  }

  // MARK: Markdown as blocks

  private static func attributed(_ text: String, inlineOnly: Bool = false) -> AttributedString? {
    try? AttributedString(markdown: text, options: .init(
      interpretedSyntax: inlineOnly ? .inlineOnlyPreservingWhitespace : .full, failurePolicy: .returnPartiallyParsedIfPossible))
  }

  private static func markdown(_ html: String, code: [String], base: URL?) -> [Block] {
    var text = markdownFromHTML(html)
    text = text.replacing(/(?m)^([ \t]*>[ \t>]*)\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\][ \t]*$/) { "\($0.1)**\($0.2.capitalized)**" }
    text = text.replacing(/(?m)^([ \t>]*(?:[-*+]|\d{1,9}[.)]) )\[( |x|X)\]/) { "\($0.1)\($0.2 == " " ? "☐" : "☑")" }
    // Foundation would take a footnote for a link to whatever its note says.
    text = text.replacing(/\[\^([^\]\s]+)\]:?/) { "\\[\($0.1)\\]" }
    text = restore(text, code)
    guard !text.allSatisfy(\.isWhitespace) else { return [] }
    guard let parsed = attributed(text) else { return [.paragraph(AttributedString(text))] }

    var leaves = [(quotes: [Int], block: Block)]()
    var run: (id: Int, intents: [PresentationIntent.IntentType], text: AttributedString)?
    var table: (id: Int, quotes: [Int], columns: Int, rows: [Int: [AttributedString]])?
    var seenItems = Set<Int>()

    func flushTable() {
      guard let done = table else { return }
      leaves.append((done.quotes, .table(done.rows.sorted { $0.key < $1.key }.map(\.value))))
      table = nil
    }
    func flush() {
      guard let leaf = run else { return }
      run = nil
      let quotes = leaf.intents.reversed().compactMap { if case .blockQuote = $0.kind { $0.identity } else { nil } }
      if let cell = leaf.intents.first, case .tableCell(let column) = cell.kind,
        let grid = leaf.intents.first(where: { if case .table = $0.kind { true } else { false } }), case .table(let columns) = grid.kind,
        let row = leaf.intents.dropFirst().first {
        if table?.id != grid.identity {
          flushTable()
          table = (grid.identity, quotes, columns.count, [:])
        }
        let index: Int = if case .tableRow(let number) = row.kind { number } else { 0 }
        var cells = table?.rows[index] ?? Array(repeating: AttributedString(), count: columns.count)
        if cells.indices.contains(column) { cells[column] = leaf.text }
        table?.rows[index] = cells
        return
      }
      flushTable()
      var depth = 0
      var item: (id: Int, number: Int, ordered: Bool)?
      for (index, intent) in leaf.intents.enumerated() {
        if case .listItem(let number) = intent.kind {
          depth += 1
          let parent = leaf.intents.dropFirst(index + 1).first
          let ordered = if case .orderedList = parent?.kind { true } else { false }
          if item == nil { item = (intent.identity, number, ordered) }
        }
      }
      switch leaf.intents.first?.kind {
      case .header(let level): leaves.append((quotes, .heading(level, leaf.text)))
      case .codeBlock:
        var body = String(leaf.text.characters)
        if body.hasSuffix("\n") { body.removeLast() }
        leaves.append((quotes, .code(body)))
      case .thematicBreak: leaves.append((quotes, .rule))
      default:
        if let item {
          let marker = seenItems.insert(item.id).inserted ? (item.ordered ? "\(item.number)." : "•") : ""
          leaves.append((quotes, .item(marker: marker, depth: depth, leaf.text)))
        } else if !leaf.text.characters.allSatisfy(\.isWhitespace) {
          leaves.append((quotes, .paragraph(leaf.text)))
        }
      }
    }
    var pictures = [(quotes: [Int], block: Block)]()
    func finishLeaf() {
      let held = pictures
      pictures = []
      flush()
      leaves += held
    }

    for piece in parsed.runs {
      let intents = piece.presentationIntent?.components ?? []
      let id = intents.first?.identity ?? -1
      if run?.id != id {
        finishLeaf()
        run = (id, intents, AttributedString())
      }
      var part = AttributedString(parsed[piece.range])
      let inline = part.inlinePresentationIntent ?? []
      if let image = part.imageURL {
        let alt = String(part.characters).replacingOccurrences(of: "\u{FFFC}", with: "")
        if isHostMedia(image), part.link == nil {
          let quotes = intents.reversed().compactMap { if case .blockQuote = $0.kind { $0.identity } else { nil } }
          pictures.append((quotes, .picture(image, alt)))
          continue
        }
        var link = AttributedString(alt.isEmpty ? "Image" : alt)
        link.link = part.link ?? image
        part = link
      } else if inline.contains(.softBreak) {
        // GitHub keeps the line breaks of a comment.
        part = AttributedString("\n")
      } else if inline.contains(.lineBreak) {
        part = AttributedString("\n")
      }
      part.presentationIntent = nil
      run?.text.append(part)
    }
    finishLeaf()
    flushTable()
    return grouped(leaves.map { ($0.quotes, linked($0.block, base: base)) }, depth: 0)
  }

  private static func grouped(_ leaves: [(quotes: [Int], block: Block)], depth: Int) -> [Block] {
    var blocks = [Block]()
    var index = 0
    while index < leaves.count {
      guard leaves[index].quotes.count > depth else {
        blocks.append(leaves[index].block)
        index += 1
        continue
      }
      let quote = leaves[index].quotes[depth]
      var end = index
      while end < leaves.count, leaves[end].quotes.count > depth, leaves[end].quotes[depth] == quote { end += 1 }
      blocks.append(.quote(grouped(Array(leaves[index..<end]), depth: depth + 1)))
      index = end
    }
    return blocks
  }

  /// Bare addresses and `#12` are links on GitHub, which Foundation leaves as text.
  private static func linked(_ block: Block, base: URL?) -> Block {
    func link(_ text: AttributedString) -> AttributedString {
      var text = text
      func mark(_ pattern: some RegexComponent, from first: Character, _ url: (Substring) -> URL?) {
        let plain = String(text.characters)
        for found in plain.ranges(of: pattern) {
          // The pattern may have taken the character before, which is no part of the link.
          let range = plain[found].firstIndex(of: first).map { $0..<found.upperBound } ?? found
          let start = text.characters.index(text.startIndex, offsetBy: plain.distance(from: plain.startIndex, to: range.lowerBound))
          let end = text.characters.index(start, offsetBy: plain.distance(from: range.lowerBound, to: range.upperBound))
          guard !text[start..<end].runs.contains(where: { $0.link != nil || $0.inlinePresentationIntent?.contains(.code) == true }),
            let target = url(plain[range]) else { continue }
          text[start..<end].link = target
        }
      }
      mark(/https?:\/\/[^\s<>()"']*[^\s<>()"'.,;:!?*\]]/, from: "h") { URL(string: String($0)) }
      if let base {
        mark(/(?:^|[^\w&\/#])#\d{1,9}\b/, from: "#") { base.appending(path: "issues/\($0.dropFirst())") }
      }
      return text
    }
    switch block {
    case .paragraph(let text): return .paragraph(link(text))
    case .item(let marker, let depth, let text): return .item(marker: marker, depth: depth, link(text))
    case .table(let rows): return .table(rows.map { $0.map(link) })
    default: return block
    }
  }
}
