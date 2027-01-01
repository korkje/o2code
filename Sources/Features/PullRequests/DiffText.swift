import AppKit
import O2Core
import SwiftUI
import T3Kit

/// A row to bring into view; the number makes asking for the same one twice count.
struct Jump: Equatable {
  let row: Int
  let number: Int
}

/// One file's diff as selectable text, with views standing under the lines that have something to say.
struct PatchText: NSViewRepresentable {
  let file: Patch
  let marked: Set<Int>
  /// Empty until they have been worked out.
  var colors: [[Syntax.Token]] = []
  /// The lines that have a view under them.
  var slots: [Int] = []
  var split = false
  var wraps = true
  /// Given the diff's height, where it stands in a page that scrolls.
  var fits: ((CGFloat) -> Void)?
  var jump: Jump?
  @Binding var selection: ClosedRange<Int>?
  var card: (Int) -> AnyView = { _ in AnyView(EmptyView()) }
  /// Offered for a selection when lines can be commented on.
  var comment: (() -> Void)?

  final class Coordinator: NSObject, NSTextViewDelegate {
    var shown: (id: UUID, marked: Set<Int>, slots: [Int])?
    var colored = false
    var pairs: (file: UUID, rows: [Pair])?
    var selection: Binding<ClosedRange<Int>?>?
    var jumped: Int?

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view = notification.object as? DiffTextView else { return }
      let range = view.selectedRange()
      // A selection that stops at the start of a line does not take that line along.
      guard let first = view.row(at: range.location), let last = view.row(at: range.location + max(range.length - 1, 0)) else { return }
      let lines = view.lines[first...last].compactMap { $0 }
      selection?.wrappedValue = lines.min().flatMap { low in lines.max().map { low...$0 } }
      // Only one side at a time has something selected.
      if let twin = view.twin, twin.selectedRange().length > 0 {
        twin.delegate = nil
        twin.setSelectedRange(NSRange(location: 0, length: 0))
        twin.delegate = self
      }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> DiffPanes { DiffPanes() }

  func updateNSView(_ panes: DiffPanes, context: Context) {
    let coordinator = context.coordinator
    coordinator.selection = $selection
    panes.fits = fits
    let rearranged = panes.arrange(split: split, wraps: wraps)
    let texts = panes.texts
    texts.forEach { $0.comment = comment }
    let same = !rearranged && coordinator.shown?.id == file.id
    if !same || coordinator.shown?.marked != marked || coordinator.shown?.slots != slots {
      coordinator.shown = (file.id, marked, slots)
      coordinator.colored = !colors.isEmpty
      if split, coordinator.pairs?.file != file.id { coordinator.pairs = (file.id, file.pairs()) }
      show(texts, pairs: split ? coordinator.pairs?.rows : nil, fresh: !same, coordinator: coordinator)
      panes.measure()
    } else if !coordinator.colored, !colors.isEmpty {
      // Colour alone, which leaves the layout, the place and the selection as they are.
      coordinator.colored = true
      for view in texts {
        guard let storage = view.textStorage else { continue }
        storage.beginEditing()
        Self.color(storage, file: file, column: view.column, colors: colors, starts: view.starts)
        storage.endEditing()
      }
    }
    if let jump, jump.number != coordinator.jumped,
      let found = texts.reversed().lazy.compactMap({ view in view.lines.firstIndex(of: jump.row).map { (view, $0) } }).first {
      coordinator.jumped = jump.number
      found.0.reveal(found.0.starts[found.1])
    }
  }

  private func show(_ texts: [DiffTextView], pairs: [Pair]?, fresh: Bool, coordinator: Coordinator) {
    // A row has room on both sides when either has a view there, so the rows stay level.
    let taken = Set(slots)
    let rooms: [Int] = pairs.map { pairs in
      pairs.indices.filter { pairs[$0].old.map(taken.contains) == true || pairs[$0].new.map(taken.contains) == true }
    } ?? slots
    for (side, view) in texts.enumerated() {
      let column = pairs.map { rows in Column(old: side == 0, lines: rows.map { side == 0 ? $0.old : $0.new }) }
      view.column = column
      view.lines = column?.lines ?? file.lines.indices.map { $0 }
      view.key = column == nil ? file.path : "\(file.path) \(side)"
    }
    for view in texts {
      view.delegate = nil
      let (output, starts) = Self.render(file, column: view.column, marked: marked, slots: rooms,
                                         heights: view.heights(rows: rooms), colors: colors)
      view.starts = starts
      let scroll = view.enclosingScrollView
      let paged = scroll is PageScrollView
      let place = scroll?.contentView.bounds.origin ?? .zero
      view.textStorage?.setAttributedString(output)
      view.show(rooms, fresh: fresh) { row in
        guard let line = view.lines[row], taken.contains(line) else { return nil }
        // A line on both sides has its view on the new one.
        if let column = view.column, column.old, file.lines[line].after != nil { return nil }
        return card(line)
      }
      if !fresh {
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        scroll?.contentView.scroll(to: place)
      } else {
        view.setSelectedRange(NSRange(location: 0, length: 0))
        if !paged { view.scrollToBeginningOfDocument(nil) }
      }
      view.delegate = coordinator
    }
  }

  /// The number a line has in the margin, on this side of the diff.
  nonisolated static func number(_ line: Patch.Line, column: Column?) -> Int? {
    guard let column else { return line.after ?? line.before }
    return column.old ? line.before : line.after
  }

  /// The diff, or one side of it, as one coloured text, and where each of its rows starts. A row in
  /// `slots` is followed by an empty line as tall as the view that goes there.
  nonisolated static func render(_ file: Patch, column: Column? = nil, marked: Set<Int>, slots: [Int] = [],
                                 heights: [Int: Double] = [:], colors syntax: [[Syntax.Token]] = []) -> (NSAttributedString, [Int]) {
    var text = ""
    var starts = [Int]()
    var runs = [(start: Int, kind: Int)]()
    var rooms = [(at: Int, row: Int)]()
    var blanks = [Int]()
    var offset = 0
    let taken = Set(slots)
    for (row, index) in (column?.lines ?? file.lines.indices.map { $0 }).enumerated() {
      let line = index.map { file.lines[$0] }
      let marked = index.map(marked.contains) == true
      let number = line.flatMap { Self.number($0, column: column) }
      // 5 is the gap across from a line that has no partner.
      let kind = if let line {
        marked ? 4 : line.before == nil && line.after == nil ? 0 : line.before == nil ? 1 : line.after == nil ? 2 : 3
      } else { 5 }
      if runs.last?.kind != kind { runs.append((offset, kind)) }
      starts.append(offset)
      let prefix = number.map { String(format: marked ? "%4ld ●" : "%4ld  ", $0) } ?? ""
      let shown = line?.text ?? ""
      if line == nil { blanks.append(offset) }
      text += prefix + shown + "\n"
      offset += prefix.utf16.count + shown.utf16.count + 1
      if taken.contains(row) {
        rooms.append((offset, row))
        runs.append((offset, 3))
        text += "\n"
        offset += 1
      }
    }
    let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let style = NSMutableParagraphStyle()
    // A wrapped line carries on under the code, past the number and the sign.
    style.headIndent = ("00000000" as NSString).size(withAttributes: [.font: font]).width
    style.lineSpacing = 2
    // Side by side every row is as tall as its partner, whatever is written on it.
    if column != nil { (style.minimumLineHeight, style.maximumLineHeight) = (15, 15) }
    let output = NSMutableAttributedString(string: text, attributes: [
      .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
    ])
    runs.append((offset, 3))
    output.beginEditing()
    for (run, end) in zip(runs, runs.dropFirst()) {
      if let color = Self.fill(run.kind), end.start > run.start {
        output.addAttribute(.backgroundColor, value: color, range: NSRange(location: run.start, length: end.start - run.start))
      }
    }
    for room in rooms {
      output.addAttributes([.paragraphStyle: Self.room(heights[room.row] ?? 90), .cardRow: room.row], range: NSRange(location: room.at, length: 1))
    }
    // Not copied along with the code.
    for blank in blanks { output.addAttribute(.cardRow, value: -1, range: NSRange(location: blank, length: 1)) }
    color(output, file: file, column: column, colors: syntax, starts: starts)
    output.endEditing()
    return (output, starts)
  }

  /// A trace of the text's color, decided where it is drawn. The system's fills come out black on a panel.
  private nonisolated static let faint = NSColor(name: nil) {
    ($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor.white : .black).withAlphaComponent(0.05)
  }

  /// Behind hunk headers, added, removed and talked-about lines, faint enough to read colored code on.
  nonisolated static func fill(_ kind: Int) -> NSColor? {
    switch kind {
    case 0, 5: faint
    case 1: .systemGreen.withAlphaComponent(0.14)
    case 2: .systemRed.withAlphaComponent(0.14)
    case 4: .systemYellow.withAlphaComponent(0.18)
    default: nil
    }
  }

  /// The system's syntax colors are faint on a tinted row, so here they lean towards the text's own.
  private nonisolated static let inks: [Syntax.Kind: NSColor] = Dictionary(uniqueKeysWithValues:
    [Syntax.Kind.keyword, .type, .string, .number, .comment, .function, .attribute, .property, .tag, .heading, .emphasis, .link].map { kind in
      (kind, kind == .comment ? Syntax.color(kind) : NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        var color = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
          color = Syntax.color(kind).usingColorSpace(.sRGB)?.blended(withFraction: 0.22, of: dark ? .white : .black) ?? .labelColor
        }
        return color
      })
    })

  nonisolated static func ink(_ kind: Syntax.Kind) -> NSColor { inks[kind] ?? .labelColor }

  nonisolated static func color(_ text: NSMutableAttributedString, file: Patch, column: Column? = nil,
                                colors: [[Syntax.Token]], starts: [Int]) {
    for (row, start) in starts.enumerated() {
      guard let index = column.map({ $0.lines[row] }) ?? row, colors.indices.contains(index), !colors[index].isEmpty,
        let number = number(file.lines[index], column: column) else { continue }
      // Past the number, its two spaces and the sign.
      let code = start + max(4, String(number).utf16.count) + 3
      for token in colors[index] where code + token.range.upperBound <= text.length {
        text.addAttribute(.foregroundColor, value: ink(token.kind),
                          range: NSRange(location: code + token.range.lowerBound, length: token.range.count))
      }
    }
  }

  nonisolated static func room(_ height: Double) -> NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = height
    style.maximumLineHeight = height
    return style
  }
}

extension NSAttributedString.Key {
  /// On the empty line that keeps room for a view: the diff row it belongs to.
  nonisolated static let cardRow = NSAttributedString.Key("o2.cardRow")
}

/// Lays the cards over the room the text keeps for them.
final class DiffTextView: NSTextView {
  var comment: (() -> Void)?
  /// A card took another height, and with it the text.
  var resized: (() -> Void)?
  /// Where each row starts, and the line of the file it shows.
  var starts = [Int]()
  var lines = [Int?]()
  var column: Column?
  /// The file, and the side of it, that the rows are of.
  var key = ""
  weak var twin: DiffTextView?
  private var cards = [Int: NSHostingView<Card>]()
  /// What each card measured, by file and row, so a file opens at the right height again.
  private var measured = [String: Double]()
  /// A row asked for, until the cards above it have their sizes.
  private var sought: (character: Int, until: ContinuousClock.Instant)?

  struct Card: View {
    let content: AnyView
    let measure: (Double) -> Void

    var body: some View {
      content.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { measure($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
  }

  func row(at character: Int) -> Int? {
    var lo = 0, hi = starts.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if starts[mid] <= character { lo = mid + 1 } else { hi = mid }
    }
    return lo > 0 ? lo - 1 : nil
  }

  /// The room a row keeps: the taller of its view here and the one across.
  private func height(_ row: Int) -> Double? {
    [measured["\(key):\(row)"], twin.flatMap { $0.measured["\($0.key):\(row)"] }].compactMap { $0 }.max()
  }

  func heights(rows: [Int]) -> [Int: Double] {
    Dictionary(rows.compactMap { row in height(row).map { (row, $0) } }) { a, _ in a }
  }

  func show(_ rows: [Int], fresh: Bool, card: (Int) -> AnyView?) {
    if fresh { sought = nil }
    for (row, view) in cards where fresh || !rows.contains(row) {
      view.removeFromSuperview()
      cards[row] = nil
    }
    for row in rows where cards[row] == nil {
      guard let content = card(row) else { continue }
      let key = key
      let view = NSHostingView(rootView: Card(content: content) { [weak self] height in
        // Later, since a view measures itself in the middle of being laid out.
        Task { self?.measure(row, key: key, height: height) }
      })
      view.sizingOptions = []
      cards[row] = view
      addSubview(view)
    }
    needsLayout = true
  }

  private func measure(_ row: Int, key: String, height: Double) {
    guard key == self.key, height > 0 else { return }
    measured["\(key):\(row)"] = height
    fit(row)
    twin?.fit(row)
  }

  private func fit(_ row: Int) {
    guard let textStorage, let height = height(row) else { return }
    var found: NSRange?
    textStorage.enumerateAttribute(.cardRow, in: NSRange(location: 0, length: textStorage.length)) { value, range, stop in
      if value as? Int == row { found = range; stop.pointee = true }
    }
    guard let found, let style = textStorage.attribute(.paragraphStyle, at: found.location, effectiveRange: nil) as? NSParagraphStyle,
      abs(style.minimumLineHeight - height) > 0.5 else { return }
    textStorage.addAttribute(.paragraphStyle, value: PatchText.room(height), range: found)
    needsLayout = true
    resized?()
    if let sought, sought.until > .now { scroll(toCharacter: sought.character) }
  }

  override func layout() {
    super.layout()
    place()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
  }

  private func place() {
    guard !cards.isEmpty, let layoutManager, let textContainer, let textStorage else { return }
    layoutManager.ensureLayout(for: textContainer)
    // Side by side the text is as wide as its longest line, so a card goes by what is in view.
    let shown = column == nil ? nil : enclosingScrollView?.contentView.bounds
    let indent = shown == nil ? 40.0 : 8
    let width = max(160, min(760, (shown?.width ?? textContainer.size.width) - indent - 8))
    textStorage.enumerateAttribute(.cardRow, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
      guard let row = value as? Int, let view = cards[row] else { return }
      let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
      let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
      let frame = NSRect(x: (shown?.minX ?? textContainerOrigin.x) + indent, y: textContainerOrigin.y + rect.minY, width: width,
                         height: rect.height)
      if view.frame != frame { view.frame = frame }
    }
  }

  /// Brings a line near the top, with a little of what leads up to it.
  func reveal(_ character: Int) {
    sought = (character, .now + .seconds(1))
    scroll(toCharacter: character)
  }

  private func scroll(toCharacter character: Int) {
    guard let layoutManager, let textContainer, let textStorage, character < textStorage.length, let scroll = enclosingScrollView else { return }
    layoutManager.ensureLayout(for: textContainer)
    sizeToFit()
    let rect = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: character), effectiveRange: nil)
    if scroll is PageScrollView {
      // The page is what moves, far enough to show some of what leads up to the line and what follows.
      scrollToVisible(NSRect(x: 0, y: max(0, rect.minY + textContainerOrigin.y - 56), width: 1, height: 260))
      return
    }
    let end = max(0, frame.height - scroll.contentView.bounds.height)
    let x = scroll.contentView.bounds.minX
    scroll.contentView.scroll(to: NSPoint(x: x, y: min(end, max(0, rect.minY + textContainerOrigin.y - 56))))
    scroll.reflectScrolledClipView(scroll.contentView)
    needsLayout = true
  }

  /// The selected code without the empty lines that only make room for cards.
  override func copy(_ sender: Any?) {
    guard let textStorage else { return super.copy(sender) }
    let text = NSMutableString()
    for value in selectedRanges {
      textStorage.enumerateAttribute(.cardRow, in: value.rangeValue) { row, range, _ in
        if row == nil { text.append((textStorage.string as NSString).substring(with: range)) }
      }
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text as String, forType: .string)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = super.menu(for: event)
    guard let menu, comment != nil else { return menu }
    let item = NSMenuItem(title: "Add Review Comment", action: #selector(addComment), keyEquivalent: "")
    item.target = self
    item.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
    menu.insertItem(.separator(), at: 0)
    menu.insertItem(item, at: 0)
    return menu
  }

  @objc private func addComment() { comment?() }
}
