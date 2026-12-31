import AppKit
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
  /// The rows that have a view under them.
  var slots: [Int] = []
  var jump: Jump?
  @Binding var selection: ClosedRange<Int>?
  var card: (Int) -> AnyView = { _ in AnyView(EmptyView()) }
  /// Offered for a selection when lines can be commented on.
  var comment: (() -> Void)?

  final class Coordinator: NSObject, NSTextViewDelegate {
    var shown: (id: UUID, marked: Set<Int>, slots: [Int])?
    var starts = [Int]()
    var selection: Binding<ClosedRange<Int>?>?
    var jumped: Int?

    private func line(at location: Int) -> Int? {
      var lo = 0, hi = starts.count
      while lo < hi {
        let mid = (lo + hi) / 2
        if starts[mid] <= location { lo = mid + 1 } else { hi = mid }
      }
      return lo > 0 ? lo - 1 : nil
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      let range = view.selectedRange()
      // A selection that stops at the start of a line does not take that line along.
      guard let first = line(at: range.location), let last = line(at: range.location + max(range.length - 1, 0)) else { return }
      selection?.wrappedValue = first...last
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    let text = DiffTextView(usingTextLayoutManager: false)
    text.autoresizingMask = .width
    text.isVerticallyResizable = true
    text.isEditable = false
    text.usesFindBar = true
    text.drawsBackground = false
    text.layoutManager?.allowsNonContiguousLayout = true
    text.textContainerInset = NSSize(width: 6, height: 8)
    text.setAccessibilityLabel("File changes")
    scroll.documentView = text
    scroll.drawsBackground = false
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let coordinator = context.coordinator
    coordinator.selection = $selection
    guard let view = scroll.documentView as? DiffTextView else { return }
    view.comment = comment
    let same = coordinator.shown?.id == file.id
    if !same || coordinator.shown?.marked != marked || coordinator.shown?.slots != slots {
      coordinator.shown = (file.id, marked, slots)
      view.delegate = nil
      let (output, starts) = Self.render(file, marked: marked, slots: slots, heights: view.heights(of: file.path, rows: slots))
      coordinator.starts = starts
      let place = scroll.contentView.bounds.origin
      view.textStorage?.setAttributedString(output)
      view.show(slots, of: file.path, fresh: !same, card: card)
      if same {
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        scroll.contentView.scroll(to: place)
      } else {
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.scrollToBeginningOfDocument(nil)
      }
      view.delegate = coordinator
    }
    if let jump, jump.number != coordinator.jumped, coordinator.starts.indices.contains(jump.row) {
      coordinator.jumped = jump.number
      view.reveal(coordinator.starts[jump.row])
    }
  }

  /// The diff as one coloured text, and where each of its lines starts. A row in `slots` is followed
  /// by an empty line as tall as the view that goes there.
  nonisolated static func render(_ file: Patch, marked: Set<Int>, slots: [Int] = [], heights: [Int: Double] = [:]) -> (NSAttributedString, [Int]) {
    var text = ""
    var starts = [Int]()
    var runs = [(start: Int, kind: Int)]()
    var rooms = [(at: Int, row: Int)]()
    var offset = 0
    let taken = Set(slots)
    for (index, line) in file.lines.enumerated() {
      let number = line.after ?? line.before
      let kind = marked.contains(index) ? 4 : number == nil ? 0 : line.before == nil ? 1 : line.after == nil ? 2 : 3
      if runs.last?.kind != kind { runs.append((offset, kind)) }
      starts.append(offset)
      let prefix = number.map { String(format: marked.contains(index) ? "%4ld ●" : "%4ld  ", $0) } ?? ""
      text += prefix + line.text + "\n"
      offset += prefix.utf16.count + line.text.utf16.count + 1
      if taken.contains(index) {
        rooms.append((offset, index))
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
    let output = NSMutableAttributedString(string: text, attributes: [
      .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
    ])
    let colors: [Int: NSColor] = [
      0: .quaternarySystemFill, 1: .systemGreen.withAlphaComponent(0.14), 2: .systemRed.withAlphaComponent(0.14),
      4: .systemYellow.withAlphaComponent(0.28),
    ]
    runs.append((offset, 3))
    output.beginEditing()
    for (run, end) in zip(runs, runs.dropFirst()) {
      if let color = colors[run.kind], end.start > run.start {
        output.addAttribute(.backgroundColor, value: color, range: NSRange(location: run.start, length: end.start - run.start))
      }
    }
    for room in rooms {
      output.addAttributes([.paragraphStyle: Self.room(heights[room.row] ?? 90), .cardRow: room.row], range: NSRange(location: room.at, length: 1))
    }
    output.endEditing()
    return (output, starts)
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
  private var cards = [Int: NSHostingView<Card>]()
  private var path = ""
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

  func heights(of path: String, rows: [Int]) -> [Int: Double] {
    Dictionary(rows.compactMap { row in measured["\(path):\(row)"].map { (row, $0) } }) { a, _ in a }
  }

  func show(_ rows: [Int], of path: String, fresh: Bool, card: (Int) -> AnyView) {
    self.path = path
    if fresh { sought = nil }
    for (row, view) in cards where fresh || !rows.contains(row) {
      view.removeFromSuperview()
      cards[row] = nil
    }
    for row in rows where cards[row] == nil {
      let view = NSHostingView(rootView: Card(content: card(row)) { [weak self] height in
        // Later, since a view measures itself in the middle of being laid out.
        Task { self?.fit(row, path: path, to: height) }
      })
      view.sizingOptions = []
      cards[row] = view
      addSubview(view)
    }
    needsLayout = true
  }

  private func fit(_ row: Int, path: String, to height: Double) {
    guard path == self.path, height > 0, let textStorage else { return }
    measured["\(path):\(row)"] = height
    var found: NSRange?
    textStorage.enumerateAttribute(.cardRow, in: NSRange(location: 0, length: textStorage.length)) { value, range, stop in
      if value as? Int == row { found = range; stop.pointee = true }
    }
    guard let found, let style = textStorage.attribute(.paragraphStyle, at: found.location, effectiveRange: nil) as? NSParagraphStyle,
      abs(style.minimumLineHeight - height) > 0.5 else { return }
    textStorage.addAttribute(.paragraphStyle, value: PatchText.room(height), range: found)
    needsLayout = true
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
    let indent = 40.0
    let width = max(160, min(760, textContainer.size.width - indent - 8))
    textStorage.enumerateAttribute(.cardRow, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
      guard let row = value as? Int, let view = cards[row] else { return }
      let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
      let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
      let frame = NSRect(x: textContainerOrigin.x + indent, y: textContainerOrigin.y + rect.minY, width: width, height: rect.height)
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
    let end = max(0, frame.height - scroll.contentView.bounds.height)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: min(end, max(0, rect.minY + textContainerOrigin.y - 56))))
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
