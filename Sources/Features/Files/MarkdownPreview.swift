import AppKit
import O2Core
import SwiftUI

/// A Markdown file as a document, to read.
struct MarkdownPreview: NSViewRepresentable {
  let text: String
  let open: (URL) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var shown: String?
    var open: (URL) -> Void = { _ in }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = link as? URL else { return false }
      open(url)
      return true
    }
  }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    let view = NSTextView(usingTextLayoutManager: false)
    view.minSize = .zero
    view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    view.isVerticallyResizable = true
    view.autoresizingMask = .width
    view.textContainer?.widthTracksTextView = true
    view.isEditable = false
    view.drawsBackground = false
    view.usesFindBar = true
    view.textContainerInset = NSSize(width: 14, height: 14)
    view.layoutManager?.allowsNonContiguousLayout = true
    view.delegate = context.coordinator
    view.setAccessibilityLabel("Preview")
    scroll.documentView = view
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.open = open
    guard context.coordinator.shown != text, let view = scroll.documentView as? NSTextView else { return }
    context.coordinator.shown = text
    view.textStorage?.setAttributedString(MarkdownText.render(text))
  }
}

/// Markdown as styled text. Foundation does the parsing.
enum MarkdownText {
  private static let size: CGFloat = 13
  private static let indent: CGFloat = 22

  static func render(_ source: String) -> NSAttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
    guard let parsed = try? AttributedString(markdown: source, options: options) else {
      return NSAttributedString(string: source, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.labelColor])
    }
    let out = NSMutableAttributedString()
    var leaf: Int?
    var paragraph = NSMutableParagraphStyle()
    var font = NSFont.systemFont(ofSize: size)
    var language: Syntax.Language?
    var codeStart: Int?
    var marked: Set<Int> = []
    var tables: [Int: NSTextTable] = [:]
    var quotes: [Int: NSTextBlock] = [:]
    var wasCell = false

    func end() {
      guard leaf != nil else { return }
      out.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: paragraph]))
      if let start = codeStart, let language { Syntax.colorize(out, in: NSRange(location: start, length: out.length - start), language) }
      codeStart = nil
      leaf = nil
    }

    for run in parsed.runs {
      let intents = run.presentationIntent?.components ?? []
      if intents.first?.identity != leaf || leaf == nil {
        end()
        leaf = intents.first?.identity ?? -1
        paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 9
        font = .systemFont(ofSize: size)
        language = nil
        var blocks: [NSTextBlock] = []
        var margin: CGFloat = 0
        var marker: String?
        var isOrdered = false
        var table: PresentationIntent.IntentType?
        var row = 0
        var column = 0
        for intent in intents.reversed() {
          switch intent.kind {
          case .blockQuote:
            let block = quotes[intent.identity] ?? QuoteBlock()
            quotes[intent.identity] = block
            blocks.append(block)
          case .orderedList:
            isOrdered = true
            margin += indent
          case .unorderedList:
            isOrdered = false
            margin += indent
          case .listItem(let ordinal): marker = marked.insert(intent.identity).inserted ? (isOrdered ? "\(ordinal)." : "•") : nil
          case .header(let level):
            font = .systemFont(ofSize: size + [9, 5, 2, 0][min(max(level, 1), 4) - 1], weight: .semibold)
            paragraph.paragraphSpacingBefore = out.length == 0 ? 0 : 10
          case .codeBlock(let hint):
            font = CodeStyle.font
            language = hint.flatMap(Syntax.Language.named)
            codeStart = out.length
            paragraph.paragraphSpacing = 0
            paragraph.lineSpacing = 2
            blocks.append(RoundedBlock(
              fill: .quaternarySystemFill, radius: 8, padding: NSSize(width: 12, height: 10), margin: .init(top: 2, left: margin, bottom: 12, right: 0)))
            margin = 0
            marker = nil
          case .thematicBreak:
            let block = NSTextBlock()
            block.fillLine()
            block.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
            block.setBorderColor(.separatorColor)
            blocks.append(block)
          case .table: table = intent
          case .tableHeaderRow: row = 0
          case .tableRow(let index): row = index
          case .tableCell(let index): column = index
          default: break
          }
        }
        if let table, case .table(let columns) = table.kind {
          let grid =
            tables[table.identity]
            ?? {
              let grid = NSTextTable()
              grid.numberOfColumns = columns.count
              grid.setContentWidth(100, type: .percentageValueType)
              return grid
            }()
          tables[table.identity] = grid
          let cell = NSTextTableBlock(table: grid, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
          cell.setWidth(0.5, type: .absoluteValueType, for: .border)
          cell.setBorderColor(.separatorColor)
          cell.setWidth(6, type: .absoluteValueType, for: .padding)
          blocks.append(cell)
          paragraph.paragraphSpacing = 0
          if row == 0 { font = .systemFont(ofSize: size, weight: .semibold) }
          let alignment = columns[safe: column]?.alignment
          paragraph.alignment = alignment == .center ? .center : alignment == .right ? .right : .left
        }
        // A table has no space of its own below it.
        if wasCell, table == nil { paragraph.paragraphSpacingBefore = max(paragraph.paragraphSpacingBefore, 9) }
        wasCell = table != nil
        paragraph.textBlocks = blocks
        if margin > 0 {
          paragraph.headIndent = margin
          paragraph.firstLineHeadIndent = marker == nil ? margin : margin - indent + 4
          paragraph.tabStops = [NSTextTab(textAlignment: .left, location: margin)]
          paragraph.paragraphSpacing = 4
        }
        if let marker {
          out.append(NSAttributedString(
            string: marker + "\t", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph]))
        }
      }
      var text = String(parsed[run.range].characters)
      if intents.contains(where: { $0.kind == .thematicBreak }) { text = "\u{00a0}" }
      let inline = run.inlinePresentationIntent ?? []
      if codeStart != nil, text.hasSuffix("\n") { text.removeLast() }
      if inline.contains(.lineBreak) { text = "\u{2028}" }
      var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
      if inline.contains(.code) {
        attributes[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
        attributes[.backgroundColor] = NSColor.quaternarySystemFill
      } else {
        var traits: NSFontDescriptor.SymbolicTraits = []
        if inline.contains(.stronglyEmphasized) { traits.insert(.bold) }
        if inline.contains(.emphasized) { traits.insert(.italic) }
        if !traits.isEmpty {
          attributes[.font] = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits.union(font.fontDescriptor.symbolicTraits)), size: font.pointSize)
        }
      }
      if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      if let link = run.link ?? run.imageURL {
        attributes[.link] = link
        attributes[.foregroundColor] = NSColor.linkColor
      }
      out.append(NSAttributedString(string: text, attributes: attributes))
    }
    end()
    return out
  }
}
