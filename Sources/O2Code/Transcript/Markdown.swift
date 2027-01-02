import AppKit
import O2Core

/// Turns Markdown into text for the transcript's text view. Foundation does the parsing.
struct Markdown {
  var size = 14.0
  var color = NSColor.labelColor
  /// Pictures to draw in their place, by the keys of `ThreadModel.pictures`.
  var pictures: [String: NSImage] = [:]

  /// Files a text shows as pictures. Those on the web stay links: loading one would tell its owner
  /// that the message was read.
  static func files(in text: String) -> [String] {
    guard text.contains("![") else { return [] }
    return text.matches(of: /!\[[^\]]*\]\(<?([^)>\s]+)>?[^)]*\)/).compactMap { match in
      let path = String(match.1).removingPercentEncoding ?? String(match.1)
      return URL(string: String(match.1))?.scheme.map { $0 == "file" } ?? true ? "file:" + path.replacing(/^file:\/\//, with: "") : nil
    }
  }

  private static let step = 24.0

  func render(_ text: String) -> NSMutableAttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
    guard let parsed = try? AttributedString(markdown: text, options: options) else {
      return NSMutableAttributedString(string: text + "\n", attributes: attributes(paragraph()))
    }
    var builder = Builder(style: self)
    for run in parsed.runs {
      builder.add(String(parsed[run.range].characters), run.presentationIntent?.components ?? [], run.inlinePresentationIntent ?? [], run.link ?? run.imageURL, image: run.imageURL)
    }
    builder.finish()
    return builder.out
  }

  func paragraph() -> NSMutableParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.lineSpacing = 4
    style.paragraphSpacing = 10
    return style
  }

  func attributes(_ paragraph: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
    [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: paragraph]
  }

  static func code(size: Double) -> NSFont { .monospacedSystemFont(ofSize: size - 1.5, weight: .regular) }

  static func codeBlock(indent: Double = 0) -> RoundedBlock {
    RoundedBlock(
      fill: .quaternarySystemFill, radius: 10, padding: NSSize(width: 14, height: 11),
      margin: .init(top: 2, left: indent, bottom: 14, right: 0))
  }

  private struct Builder {
    let style: Markdown
    let out = NSMutableAttributedString()

    private var leaf: Int?
    private var paragraph = NSMutableParagraphStyle()
    private var font = NSFont.systemFont(ofSize: 14)
    private var isCode = false
    private var language: String?
    private var code: (start: Int, language: Syntax.Language)?
    private var wasInList = false
    private var seenItems: Set<Int> = []
    private var blocks: [Int: NSTextBlock] = [:]
    /// Where the cells of the table start in the text, row by row.
    private var cells: [[Int]] = []
    private var table: (id: Int, table: NSTextTable, alignments: [NSTextAlignment], row: Int, rowId: Int, column: Int, isHeader: Bool)?

    init(style: Markdown) { self.style = style }

    mutating func add(_ text: String, _ intents: [PresentationIntent.IntentType], _ inline: InlinePresentationIntent, _ link: URL?, image: URL?) {
      if intents.first?.identity != leaf || leaf == nil {
        endParagraph()
        leaf = intents.first?.identity
        begin(intents)
      }
      if case .thematicBreak = intents.first?.kind { return }
      if let image, image.scheme == nil || image.isFileURL, let picture = style.pictures["file:" + image.path(percentEncoded: false)] {
        let drawn = BlockRenderer.picture(picture, name: text, within: NSSize(width: 560, height: 420))
        drawn.addAttributes([.link: image, .paragraphStyle: paragraph, .font: font], range: NSRange(location: 0, length: drawn.length))
        out.append(drawn)
        return
      }
      var text = text
      if isCode, text.hasSuffix("\n") { text.removeLast() }
      if inline.contains(.lineBreak) { text = "\u{2028}" }
      var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: style.color, .paragraphStyle: paragraph]
      if inline.contains(.code) {
        attributes[.font] = Markdown.code(size: font.pointSize)
        attributes[.backgroundColor] = ChipLayoutManager.chip
        // A path in a folder opens the file. It keeps the look of code, as most of them are only mentioned.
        if link == nil, text.wholeMatch(of: /(?:~\/|\.{1,2}\/|\/)?(?:[\w.@+\-\[\]()]+\/)+[\w.@+\-\[\]()]*\.[A-Za-z]\w{0,9}(?::\d+(?:[:\-]\d+)?)?/) != nil,
          let url = URL(string: text.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.union(.init(charactersIn: ":"))) ?? text) {
          attributes[.link] = url
        }
      } else {
        var traits: NSFontDescriptor.SymbolicTraits = []
        if inline.contains(.stronglyEmphasized) { traits.insert(.bold) }
        if inline.contains(.emphasized) { traits.insert(.italic) }
        if !traits.isEmpty {
          let descriptor = font.fontDescriptor.withSymbolicTraits(traits.union(font.fontDescriptor.symbolicTraits))
          attributes[.font] = NSFont(descriptor: descriptor, size: font.pointSize)
        }
      }
      if isCode {
        attributes[.codeToCopy] = text
        if let language { attributes[.codeLanguage] = language }
      }
      if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      if let link {
        attributes[.link] = link
        attributes[.foregroundColor] = NSColor.linkColor
      }
      out.append(NSAttributedString(string: text, attributes: attributes))
    }

    mutating func finish() {
      endParagraph()
      endTable()
    }

    private mutating func endParagraph() {
      guard leaf != nil else { return }
      var end: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
      if let code {
        Syntax.colorize(out, in: NSRange(location: code.start, length: out.length - code.start), code.language)
        // To the right of the last line one points at its end, which is where the copy button is.
        if code.start < out.length {
          for key in [NSAttributedString.Key.codeToCopy, .codeLanguage] { end[key] = out.attribute(key, at: code.start, effectiveRange: nil) }
        }
      }
      code = nil
      out.append(NSAttributedString(string: "\n", attributes: end))
      leaf = nil
    }

    private mutating func begin(_ intents: [PresentationIntent.IntentType]) {
      paragraph = style.paragraph()
      font = .systemFont(ofSize: style.size)
      isCode = false
      var indent = 0.0
      var enclosing: [NSTextBlock] = []
      var marker: String?
      var isOrdered = false
      var tableIntent: PresentationIntent.IntentType?
      var row: (id: Int, isHeader: Bool)?
      var column = 0

      for intent in intents.reversed() {
        switch intent.kind {
        case .blockQuote:
          let block = blocks[intent.identity] ?? QuoteBlock()
          blocks[intent.identity] = block
          enclosing.append(block)
        case .orderedList: isOrdered = true; indent += Markdown.step
        case .unorderedList: isOrdered = false; indent += Markdown.step
        case .listItem(let ordinal):
          marker = seenItems.insert(intent.identity).inserted ? (isOrdered ? "\(ordinal)." : "•") : nil
        case .header(let level):
          font = .systemFont(ofSize: style.size + [8, 5, 2, 0][min(level, 4) - 1], weight: .semibold)
          paragraph.paragraphSpacingBefore = out.length == 0 ? 0 : 8
          paragraph.paragraphSpacing = 6
        case .codeBlock(let hint):
          isCode = true
          language = hint.map { String($0.prefix { !$0.isWhitespace && $0 != "{" }) }.flatMap { $0.isEmpty ? nil : $0 }
          code = hint.flatMap { Syntax.Language.named(String($0.prefix { !$0.isWhitespace && $0 != "{" })) }.map { (out.length, $0) }
          font = Markdown.code(size: style.size)
          paragraph.paragraphSpacing = 0
          paragraph.lineSpacing = 3
          enclosing.append(Markdown.codeBlock(indent: indent))
          indent = 0
          marker = nil
        case .thematicBreak:
          let block = NSTextBlock()
          block.fillLine()
          block.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
          block.setBorderColor(.separatorColor)
          block.setWidth(8, type: .absoluteValueType, for: .margin, edge: .minY)
          enclosing.append(block)
          paragraph.maximumLineHeight = 10
        case .table: tableIntent = intent
        case .tableHeaderRow: row = (intent.identity, true)
        case .tableRow: row = (intent.identity, false)
        case .tableCell(let index): column = index
        default: break
        }
      }

      if let tableIntent, let row {
        beginCell(tableIntent, row, column)
        return
      }
      endTable()
      paragraph.textBlocks = enclosing
      let isInList = indent > 0
      if isInList {
        paragraph.headIndent = indent
        paragraph.firstLineHeadIndent = marker == nil ? indent : indent - Markdown.step + 6
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
        paragraph.paragraphSpacing = 5
      } else if wasInList, !isCode {
        paragraph.paragraphSpacingBefore = max(paragraph.paragraphSpacingBefore, 7)
      }
      wasInList = isInList
      if let marker {
        let color = isOrdered ? NSColor.secondaryLabelColor : style.color
        out.append(NSAttributedString(string: marker + "\t", attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]))
      }
    }

    // MARK: Tables

    private mutating func beginCell(_ intent: PresentationIntent.IntentType, _ row: (id: Int, isHeader: Bool), _ column: Int) {
      if table?.id != intent.identity {
        endTable()
        guard case .table(let columns) = intent.kind else { return }
        let grid = NSTextTable()
        grid.numberOfColumns = columns.count
        grid.setContentWidth(100, type: .percentageValueType)
        grid.hidesEmptyCells = false
        let alignments = columns.map { column -> NSTextAlignment in
          switch column.alignment {
          case .center: .center
          case .right: .right
          default: .left
          }
        }
        cells = []
        table = (intent.identity, grid, alignments, 0, row.id, 0, row.isHeader)
      } else if table?.rowId != row.id {
        fillCells(upTo: table!.alignments.count)
        table!.row += 1
        table!.rowId = row.id
        table!.column = 0
        table!.isHeader = row.isHeader
      }
      // The parser leaves empty cells out, but the grid needs them all.
      fillCells(upTo: column)
      styleCell(column)
      table!.column = column + 1
    }

    private mutating func fillCells(upTo end: Int) {
      while let column = table?.column, column < end {
        styleCell(column)
        out.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: paragraph]))
        table!.column += 1
      }
    }

    private mutating func styleCell(_ column: Int) {
      guard let table else { return }
      while cells.count <= table.row { cells.append([]) }
      cells[table.row].append(out.length)
      let cell = NSTextTableBlock(table: table.table, startingRow: table.row, rowSpan: 1, startingColumn: column, columnSpan: 1)
      cell.setWidth(9, type: .absoluteValueType, for: .padding, edge: .minY)
      cell.setWidth(9, type: .absoluteValueType, for: .padding, edge: .maxY)
      cell.setWidth(column == 0 ? 0 : 10, type: .absoluteValueType, for: .padding, edge: .minX)
      cell.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
      cell.setBorderColor(.separatorColor)
      cell.verticalAlignment = .topAlignment
      paragraph = style.paragraph()
      paragraph.paragraphSpacing = 0
      paragraph.lineSpacing = 2
      paragraph.alignment = column < table.alignments.count ? table.alignments[column] : .left
      paragraph.textBlocks = [cell]
      font = .systemFont(ofSize: style.size, weight: table.isHeader ? .semibold : .regular)
    }

    /// The whole table for the copy button: as Markdown, and in columns for a spreadsheet.
    private func offerCopy() {
      guard let start = cells.first?.first else { return }
      let text = out.string as NSString
      let ends = cells.flatMap(\.self).dropFirst() + [out.length]
      var places = ends.makeIterator()
      let rows = cells.map { row in
        row.map { start in text.substring(with: NSRange(location: start, length: max(0, (places.next() ?? start) - start))).trimmingCharacters(in: .whitespacesAndNewlines) }
      }
      out.addAttribute(.codeToCopy, value: CopiedTable(rows: rows), range: NSRange(location: start, length: out.length - start))
    }

    private mutating func endTable() {
      guard let count = table?.alignments.count else { return }
      fillCells(upTo: count)
      table = nil
      offerCopy()
      // Keeps the next block away from the last row; a table has no margin of its own.
      let gap = NSMutableParagraphStyle()
      gap.maximumLineHeight = 12
      out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 8), .paragraphStyle: gap]))
    }
  }
}

/// A table as it goes to the clipboard.
nonisolated final class CopiedTable: NSObject {
  let rows: [[String]]
  init(rows: [[String]]) { self.rows = rows }

  override func isEqual(_ object: Any?) -> Bool { (object as? CopiedTable)?.rows == rows }
  override var hash: Int { rows.hashValue }

  private func flat(_ cell: String) -> String { cell.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

  var markdown: String {
    var lines = rows.map { "| " + $0.map { flat($0).replacing("|", with: "\\|") }.joined(separator: " | ") + " |" }
    if let first = rows.first { lines.insert("| " + first.map { _ in "---" }.joined(separator: " | ") + " |", at: 1) }
    return lines.joined(separator: "\n")
  }

  var columns: String { rows.map { $0.map(flat).joined(separator: "\t") }.joined(separator: "\n") }

  var html: String {
    func safe(_ text: String) -> String { text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\n", with: "<br>") }
    let lines = rows.enumerated().map { index, row in "<tr>" + row.map { index == 0 ? "<th>\(safe($0))</th>" : "<td>\(safe($0))</td>" }.joined() + "</tr>" }
    return "<meta charset=\"utf-8\"><table>" + lines.joined() + "</table>"
  }

  /// Each app takes what suits it: a message box Markdown, a spreadsheet cells, a document a table.
  func write(to board: NSPasteboard) {
    board.clearContents()
    board.setString(markdown, forType: .string)
    board.setString(columns, forType: .tabularText)
    board.setString(html, forType: .html)
  }
}
