import AppKit
import O2Core
import SwiftUI

/// Where each line of a text starts, to number lines and to find them.
nonisolated struct LineIndex: Sendable, Equatable {
  /// UTF-16 offsets, one per line.
  var starts: [Int]

  init(_ text: String) {
    var starts = [0]
    var offset = 0
    var previous: UInt16 = 0
    for unit in text.utf16 {
      offset += 1
      if unit == 10 {
        if previous == 13 { starts[starts.count - 1] = offset } else { starts.append(offset) }
      } else if unit == 13 {
        starts.append(offset)
      }
      previous = unit
    }
    self.starts = starts
  }

  /// The line holding an offset, counting from one.
  func line(at offset: Int) -> Int {
    var low = 0
    var high = starts.count - 1
    while low < high {
      let middle = (low + high + 1) / 2
      if starts[middle] <= offset { low = middle } else { high = middle - 1 }
    }
    return low + 1
  }

  /// The characters of a line, its line break included.
  func range(of line: Int, length: Int) -> NSRange {
    let number = min(max(line, 1), starts.count)
    let start = starts[number - 1]
    let end = number < starts.count ? starts[number] : length
    return NSRange(location: start, length: max(0, end - start))
  }
}

/// What a file view can be asked to do from outside, such as go to a line.
@Observable final class EditorControl {
  /// A line to show and select.
  var line: Int?
  var endLine: Int?
}

/// A file as text with line numbers and syntax colours, editable when the file can be written.
struct CodeEditor: NSViewRepresentable {
  let document: FileDocument
  let control: EditorControl
  let wrap: Bool
  /// Lines with a comment attached, by their last line.
  let comments: [Int: String]
  /// Comment on these lines, anchored at a view.
  let comment: (ClosedRange<Int>, [String], NSView, NSRect) -> Void
  let openComment: (String, NSView, NSRect) -> Void
  let menu: (Int) -> [NSMenuItem]

  func makeCoordinator() -> CodeCoordinator { CodeCoordinator(document: document) }

  func makeNSView(context: Context) -> NSScrollView { context.coordinator.make() }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let coordinator = context.coordinator
    coordinator.view = self
    coordinator.update(version: document.version, editable: document.isEditable, wrap: wrap)
    if let line = control.line {
      let end = control.endLine
      Task { @MainActor in
        control.line = nil
        control.endLine = nil
        coordinator.go(to: line, through: end)
      }
    }
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: CodeCoordinator) {
    coordinator.close()
  }
}

final class CodeCoordinator: NSObject, NSTextViewDelegate, NSLayoutManagerDelegate {
  let document: FileDocument
  var view: CodeEditor?
  let scroll = NSScrollView()
  private(set) var text: CodeTextView!
  private var ruler: LineRuler!
  private let layout = NSLayoutManager()
  private(set) var lines = LineIndex("")
  private var tokens: [[Syntax.Token]] = []
  private var tokenLines = LineIndex("")
  private var painting: Task<Void, Never>?
  private var version = -1
  private var wraps: Bool?
  private var painted = NSRange(location: 0, length: 0)
  private var settling: Task<Void, Never>?
  private var settledWidth: CGFloat = 0

  init(document: FileDocument) { self.document = document }

  func make() -> NSScrollView {
    layout.allowsNonContiguousLayout = true
    document.storage.addLayoutManager(layout)
    let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 4
    layout.addTextContainer(container)
    text = CodeTextView(frame: .zero, textContainer: container)
    text.coordinator = self
    text.delegate = self
    text.isRichText = false
    text.allowsUndo = true
    text.usesFindBar = true
    text.isIncrementalSearchingEnabled = true
    text.isAutomaticQuoteSubstitutionEnabled = false
    text.isAutomaticDashSubstitutionEnabled = false
    text.isAutomaticTextReplacementEnabled = false
    text.isAutomaticSpellingCorrectionEnabled = false
    text.isContinuousSpellCheckingEnabled = false
    text.isGrammarCheckingEnabled = false
    text.isAutomaticTextCompletionEnabled = false
    text.isAutomaticLinkDetectionEnabled = false
    text.smartInsertDeleteEnabled = false
    text.inlinePredictionType = .no
    text.writingToolsBehavior = .none
    text.drawsBackground = false
    text.insertionPointColor = .labelColor
    text.textContainerInset = NSSize(width: 0, height: 6)
    text.minSize = .zero
    text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    text.isVerticallyResizable = true
    text.typingAttributes = attributes
    text.setAccessibilityLabel(document.key.path)
    scroll.documentView = text
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.findBarPosition = .aboveContent
    ruler = LineRuler(scrollView: scroll, orientation: .verticalRuler)
    ruler.coordinator = self
    ruler.clientView = text
    scroll.verticalRulerView = ruler
    scroll.hasVerticalRuler = true
    scroll.rulersVisible = true
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    scroll.contentView.postsFrameChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.frameDidChangeNotification, object: scroll.contentView)
    return scroll
  }

  private var attributes: [NSAttributedString.Key: Any] {
    [.font: CodeStyle.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
  }

  private var paragraph: NSParagraphStyle {
    let style = CodeStyle.paragraph.mutableCopy() as! NSMutableParagraphStyle
    style.lineBreakMode = .byWordWrapping
    style.minimumLineHeight = CodeStyle.lineHeight
    style.maximumLineHeight = CodeStyle.lineHeight
    return style
  }

  func update(version: Int, editable: Bool, wrap: Bool) {
    if text.isEditable != editable { text.isEditable = editable }
    if wraps != wrap {
      wraps = wrap
      let container = text.textContainer!
      container.widthTracksTextView = wrap
      text.isHorizontallyResizable = !wrap
      text.autoresizingMask = wrap ? [.width] : []
      scroll.hasHorizontalScroller = !wrap
      let width = scroll.contentSize.width
      container.size = NSSize(width: wrap ? width : .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
      text.frame.size.width = max(width, 100)
    }
    if version != self.version {
      let isFirst = self.version < 0
      self.version = version
      let selection = text.selectedRange()
      let origin = scroll.contentView.bounds.origin
      document.storage.setAttributes(attributes, range: NSRange(location: 0, length: document.storage.length))
      reindex()
      // A reload keeps the place.
      if !isFirst {
        text.setSelectedRange(NSRange(location: min(selection.location, document.storage.length), length: 0))
        scroll.contentView.scroll(to: origin)
        text.undoManager?.removeAllActions()
      }
      paint(after: .zero)
      settle()
    }
    ruler.needsDisplay = true
  }

  func close() {
    document.flush()
    painting?.cancel()
    settling?.cancel()
    NotificationCenter.default.removeObserver(self)
    document.storage.removeLayoutManager(layout)
  }

  private func reindex() {
    lines = LineIndex(document.storage.string)
    ruler.update()
  }

  func textDidChange(_ notification: Notification) {
    reindex()
    document.edited()
    paint(after: .milliseconds(150))
  }

  /// New lines end the way the file's other lines do.
  func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
    let string = textView.string as NSString
    let line = string.lineRange(for: NSRange(location: textView.selectedRange().location, length: 0))
    let indent = string.substring(with: line).prefix { $0 == " " || $0 == "\t" }
    let before = textView.selectedRange().location - line.location
    textView.insertText(document.lineBreak + indent.prefix(max(0, before)), replacementRange: textView.selectedRange())
    return true
  }

  // MARK: Colours

  private func paint(after delay: Duration) {
    painting?.cancel()
    guard let language = Syntax.Language.of(path: document.key.path) else { return }
    let source = document.storage.string
    painting = Task {
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      let (index, tokens) = await Self.read(source, language)
      guard !Task.isCancelled else { return }
      self.tokens = tokens
      tokenLines = index
      colorize(all: true)
    }
  }

  @concurrent nonisolated private static func read(_ source: String, _ language: Syntax.Language) async -> (LineIndex, [[Syntax.Token]]) {
    (LineIndex(source), Syntax.tokens(lines: TextLines.split(source), language))
  }

  @objc private func scrolled() {
    ruler.needsDisplay = true
    colorize(all: false)
    // Another width wraps lines differently.
    if wraps == true, scroll.contentSize.width != settledWidth { settle() }
  }

  /// TextKit only guesses the height of what it has not laid out, so a long file is laid out in slices until the scroller is right.
  private func settle() {
    settling?.cancel()
    settledWidth = scroll.contentSize.width
    guard lines.starts.count > 2_000 else { return }
    settling = Task {
      // Not while the panel is still being dragged wider.
      try? await Task.sleep(for: .milliseconds(200))
      var done = 0
      while !Task.isCancelled, done < document.storage.length {
        let length = min(10_000, document.storage.length - done)
        layout.ensureLayout(forCharacterRange: NSRange(location: done, length: length))
        done += length
        try? await Task.sleep(for: .milliseconds(4))
      }
      if !Task.isCancelled { ruler.needsDisplay = true }
    }
  }

  /// Colours what is in view. The rest waits until it is scrolled to, which keeps long files quick.
  private func colorize(all: Bool) {
    guard !tokens.isEmpty, let container = text.textContainer else { return }
    let rect = scroll.contentView.bounds.insetBy(dx: 0, dy: -200)
    let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
    let visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    if !all, visible.location >= painted.location, visible.upperBound <= painted.upperBound { return }
    let length = document.storage.length
    let first = tokenLines.line(at: visible.location)
    let last = tokenLines.line(at: min(visible.upperBound, length))
    let start = tokenLines.starts[first - 1]
    let end = min(length, last < tokenLines.starts.count ? tokenLines.starts[last] : length)
    guard end >= start else { return }
    painted = NSRange(location: start, length: end - start)
    layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: painted)
    for number in first...last where number <= tokens.count {
      let offset = tokenLines.starts[number - 1]
      for token in tokens[number - 1] where offset + token.range.upperBound <= length {
        layout.addTemporaryAttribute(
          .foregroundColor, value: Syntax.color(token.kind), forCharacterRange: NSRange(location: offset + token.range.lowerBound, length: token.range.count))
      }
    }
  }

  // MARK: Lines

  /// Scrolls a line to the middle and selects it, with the lines up to `end`.
  func go(to line: Int, through end: Int?) {
    let length = document.storage.length
    var range = lines.range(of: line, length: length)
    if let end, end > line { range = NSUnionRange(range, lines.range(of: end, length: length)) }
    scroll.layoutSubtreeIfNeeded()
    text.setSelectedRange(range)
    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    layout.ensureLayout(forGlyphRange: NSRange(location: 0, length: glyphs.upperBound))
    let rect = layout.boundingRect(forGlyphRange: glyphs, in: text.textContainer!)
    let height = scroll.contentView.bounds.height
    let y = max(0, rect.minY + text.textContainerOrigin.y - height / 3)
    // The ruler holds the text off with a negative x, which stays.
    scroll.contentView.scroll(to: NSPoint(x: -scroll.contentView.contentInsets.left, y: min(y, max(0, text.frame.height - height))))
    scroll.reflectScrolledClipView(scroll.contentView)
    colorize(all: true)
  }

  /// The lines the selection touches.
  var selectedLines: ClosedRange<Int> {
    let selection = text.selectedRange()
    let first = lines.line(at: selection.location)
    // A selection that ends at the start of a line does not include that line.
    let last = lines.line(at: selection.length == 0 ? selection.location : selection.upperBound - 1)
    return first...max(first, last)
  }

  func select(_ range: ClosedRange<Int>) {
    let length = document.storage.length
    text.setSelectedRange(NSUnionRange(lines.range(of: range.lowerBound, length: length), lines.range(of: range.upperBound, length: length)))
  }

  func comment(on range: ClosedRange<Int>) {
    guard let view else { return }
    let all = TextLines.split(document.storage.string)
    let rect = ruler.rect(ofLine: range.upperBound) ?? NSRect(x: 0, y: 0, width: ruler.bounds.width, height: 17)
    view.comment(range, all, ruler, rect)
  }

  fileprivate func rect(ofLine line: Int) -> NSRect? {
    guard line >= 1, line <= lines.starts.count else { return nil }
    let range = lines.range(of: line, length: document.storage.length)
    if range.length == 0 { return layout.extraLineFragmentRect }
    let glyph = layout.glyphIndexForCharacter(at: range.location)
    return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
  }

  /// The lines on screen with where their first row stands, in the text view's coordinates.
  fileprivate func visibleLines() -> [(line: Int, rect: NSRect)] {
    guard let container = text.textContainer else { return [] }
    let glyphs = layout.glyphRange(forBoundingRect: scroll.contentView.bounds, in: container)
    let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    var result: [(Int, NSRect)] = []
    var line = lines.line(at: characters.location)
    while line <= lines.starts.count, lines.starts[line - 1] <= characters.upperBound {
      if var rect = rect(ofLine: line) {
        rect.origin.y += text.textContainerOrigin.y
        result.append((line, rect))
      }
      line += 1
    }
    return result
  }
}

final class CodeTextView: NSTextView {
  weak var coordinator: CodeCoordinator?

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = super.menu(for: event) ?? NSMenu()
    guard let coordinator, let view = coordinator.view else { return menu }
    let point = convert(event.locationInWindow, from: nil)
    let line = coordinator.lines.line(at: characterIndexForInsertion(at: point))
    var items = [actionItem("Comment on Lines…") { [weak coordinator] in
      guard let coordinator else { return }
      let selected = coordinator.selectedLines
      coordinator.comment(on: selected.contains(line) ? selected : line...line)
    }]
    items += view.menu(line)
    items.append(.separator())
    for (index, item) in items.enumerated() { menu.insertItem(item, at: index) }
    return menu
  }

  /// Keys never reach a file that is only read.
  override func keyDown(with event: NSEvent) {
    // ⌥Return comments on the selected lines.
    if event.keyCode == 36, event.modifierFlags.contains(.option), let coordinator {
      coordinator.comment(on: coordinator.selectedLines)
    } else {
      super.keyDown(with: event)
    }
  }
}

/// Line numbers. Clicking or dragging over them picks lines to comment on.
final class LineRuler: NSRulerView {
  weak var coordinator: CodeCoordinator?
  private var anchor: Int?
  private var picked: ClosedRange<Int>?

  override init(scrollView: NSScrollView?, orientation: NSRulerView.Orientation) {
    super.init(scrollView: scrollView, orientation: orientation)
    clipsToBounds = true
  }

  required init(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func update() {
    let digits = max(3, String(coordinator?.lines.starts.count ?? 0).count)
    let width = CGFloat(digits) * 7 + 24
    if abs(ruleThickness - width) > 0.5 { ruleThickness = width }
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) { drawHashMarksAndLabels(in: dirtyRect) }

  override func drawHashMarksAndLabels(in rect: NSRect) {
    CodeStyle.plainly(in: self) { labels(in: rect) }
  }

  private func labels(in rect: NSRect) {
    guard let coordinator, let text = coordinator.text else { return }
    let origin = convert(NSPoint.zero, from: text).y
    let comments = coordinator.view?.comments ?? [:]
    for (line, fragment) in coordinator.visibleLines() {
      let y = origin + fragment.minY
      if picked?.contains(line) == true {
        NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).setFill()
        NSRect(x: 0, y: y, width: bounds.width, height: fragment.height).fill(using: .sourceOver)
      }
      let number = String(line) as NSString
      let attributes: [NSAttributedString.Key: Any] = [.font: CodeStyle.numberFont, .foregroundColor: NSColor.secondaryLabelColor]
      number.draw(at: NSPoint(x: bounds.width - 6 - number.size(withAttributes: attributes).width, y: y + 2), withAttributes: attributes)
      if comments[line] != nil,
        let image = NSImage(systemSymbolName: "text.bubble.fill", accessibilityDescription: "Comment")?
          .withSymbolConfiguration(.init(pointSize: 10, weight: .regular).applying(.init(paletteColors: [.controlAccentColor])))
      {
        image.draw(
          in: NSRect(x: 3, y: y + 3, width: image.size.width, height: image.size.height), from: .zero, operation: .sourceOver, fraction: 1,
          respectFlipped: true, hints: nil)
      }
    }
    NSColor.separatorColor.setFill()
    NSRect(x: bounds.width - 1, y: rect.minY, width: 1, height: rect.height).fill()
  }

  private func line(at event: NSEvent) -> Int? {
    guard let coordinator, let text = coordinator.text else { return nil }
    let y = text.convert(event.locationInWindow, from: nil).y
    return coordinator.visibleLines().last { $0.rect.minY <= y }?.line
  }

  override func mouseDown(with event: NSEvent) {
    guard let line = line(at: event), let coordinator else { return }
    if convert(event.locationInWindow, from: nil).x < 18, let id = coordinator.view?.comments[line], let rect = rect(ofLine: line) {
      coordinator.view?.openComment(id, self, rect)
      return
    }
    anchor = event.modifierFlags.contains(.shift) ? coordinator.selectedLines.lowerBound : line
    pick(line)
  }

  override func mouseDragged(with event: NSEvent) {
    if let line = line(at: event) { pick(line) }
  }

  override func mouseUp(with event: NSEvent) {
    guard let picked else { return }
    anchor = nil
    coordinator?.comment(on: picked)
    self.picked = nil
    needsDisplay = true
  }

  private func pick(_ line: Int) {
    let from = anchor ?? line
    picked = min(from, line)...max(from, line)
    coordinator?.select(picked!)
    needsDisplay = true
  }

  func rect(ofLine line: Int) -> NSRect? {
    guard let coordinator, let text = coordinator.text, let found = coordinator.visibleLines().first(where: { $0.line == line }) else { return nil }
    return NSRect(x: 0, y: convert(NSPoint.zero, from: text).y + found.rect.minY, width: bounds.width, height: found.rect.height)
  }
}
