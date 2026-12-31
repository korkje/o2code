import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The whole thread as one native text view, so selection, copy, find and Look Up work across it.
struct TranscriptView: NSViewRepresentable {
  @Environment(AppModel.self) private var model
  let thread: ThreadModel
  let insets: EdgeInsets
  let reserve: Double

  func makeCoordinator() -> Coordinator { Coordinator(thread: thread, model: model) }

  func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }

  func updateNSView(_ view: NSScrollView, context: Context) {
    context.coordinator.update(blocks: thread.blocks, outputs: thread.outputs, hasOlder: thread.detail.olderCursor != nil, insets: insets, reserve: reserve)
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    let scroll = NSScrollView()
    private let text: TranscriptTextView
    private let thread: ThreadModel
    private let model: AppModel
    private let renderer = BlockRenderer()

    private var pieces: [Piece] = []
    private var lengths: [Int] = []
    private var opened: Set<String> = []
    private var outputs: [String: String] = [:]
    private var blocks: [Block] = []
    private var hasOlder = false
    private var reserve = 0.0
    private var followsEnd = true

    init(thread: ThreadModel, model: AppModel) {
      self.thread = thread
      self.model = model
      text = TranscriptTextView.make()
      super.init()
      text.delegate = self
      scroll.documentView = text
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.automaticallyAdjustsContentInsets = false
      scroll.contentView.postsBoundsChangedNotifications = true
      scroll.postsFrameChangedNotifications = true
      let center = NotificationCenter.default
      center.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll)
      center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    func update(blocks: [Block], outputs: [String: String], hasOlder: Bool, insets: EdgeInsets, reserve: Double) {
      self.blocks = blocks
      self.outputs = outputs
      self.hasOlder = hasOlder
      let next = NSEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
      let changesInsets = scroll.contentInsets.top != next.top || scroll.contentInsets.bottom != next.bottom
      if changesInsets { scroll.contentInsets = next }
      self.reserve = reserve
      refresh()
      if changesInsets, followsEnd { scrollToEnd() }
    }

    @objc private func resized() {
      refresh()
      if followsEnd { scrollToEnd() }
    }

    // MARK: Content

    private func refresh() {
      let available = scroll.contentSize.width - reserve
      guard available > 100 else { return }
      let column = min(Column.text, available - 2 * Column.margin)
      text.place(column: column, x: (available - column) / 2)

      let next = blocks.flatMap { block -> [Piece] in
        if case .answer(let entry) = block {
          let chunks = MarkdownChunks.split(entry.content.text)
          return chunks.enumerated().map { index, text in
            Piece(id: "\(entry.id)#\(index)", content: .answer(text, isLast: index == chunks.count - 1))
          }
        }
        var piece = Piece(id: block.id, content: .block(block))
        switch block {
        case .user: piece.width = column
        case .work(let id, let entries, _, _):
          if opened.contains(id) { piece.opened[id] = "" }
          for entry in entries where opened.contains(entry.id) { piece.opened[entry.id] = outputs[entry.id] ?? "" }
        default: break
        }
        return [piece]
      }
      guard next != pieces else { return }
      apply(next)
    }

    /// Replaces only the pieces that changed, so a streaming answer leaves the rest of the text,
    /// its layout and any selection alone.
    private func apply(_ next: [Piece]) {
      guard let storage = text.textStorage else { return }
      let follow = followsEnd
      let (oldHeight, oldTop) = (text.frame.height, scroll.contentView.bounds.minY)
      var editEnd = 0
      storage.beginEditing()
      if next.count == pieces.count, zip(next, pieces).allSatisfy({ $0.id == $1.id }) {
        var location = 0
        for index in next.indices {
          if next[index] != pieces[index] {
            let drawn = renderer.render(next[index])
            storage.replaceCharacters(in: NSRange(location: location, length: lengths[index]), with: drawn)
            lengths[index] = drawn.length
            editEnd = location + drawn.length
          }
          location += lengths[index]
        }
      } else {
        let limit = min(next.count, pieces.count)
        var head = 0
        while head < limit, next[head] == pieces[head] { head += 1 }
        var tail = 0
        while tail < limit - head, next[next.count - 1 - tail] == pieces[pieces.count - 1 - tail] { tail += 1 }
        let drawn = next[head..<(next.count - tail)].map(renderer.render)
        let joined = NSMutableAttributedString()
        drawn.forEach(joined.append)
        let start = lengths[..<head].reduce(0, +)
        let replaced = lengths[head..<(lengths.count - tail)]
        storage.replaceCharacters(in: NSRange(location: start, length: replaced.reduce(0, +)), with: joined)
        lengths.replaceSubrange(replaced.indices, with: drawn.map(\.length))
        editEnd = tail > 0 ? start + joined.length : storage.length
      }
      storage.endEditing()
      pieces = next
      text.fit()

      if follow {
        scrollToEnd()
      } else if editEnd < storage.length, text.top(ofCharacter: editEnd) - (text.frame.height - oldHeight) <= oldTop {
        // The change was above what is on screen: keep what the reader sees in place.
        move(to: oldTop + text.frame.height - oldHeight)
      }
    }

    // MARK: Scrolling

    private var end: Double {
      max(-scroll.contentInsets.top, text.frame.height + scroll.contentInsets.bottom - scroll.contentView.bounds.height)
    }

    private func scrollToEnd() { move(to: end) }

    private func move(to y: Double) {
      isMoving = true
      scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
      scroll.reflectScrolledClipView(scroll.contentView)
      isMoving = false
    }

    private var isMoving = false

    /// The end as it was when the position was last judged.
    private var knownEnd = 0.0

    @objc private func scrolled() {
      guard !isMoving else { return }
      let y = scroll.contentView.bounds.minY
      // Growing text and resizing move the view too. Only a person's own scrolling, with the end
      // where it was, says whether they want to follow it.
      defer { knownEnd = end }
      guard end == knownEnd else { return }
      followsEnd = y >= end - 30
      if hasOlder, y < 400, !thread.isLoadingOlder { Task { await thread.loadOlder() } }
    }

    // MARK: Clicks

    func textView(_ view: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
      guard let url = link as? URL else { return true }
      switch TranscriptAction(url) {
      case .toggle(let id): toggle(id)
      case .diff(let turn): model.show(.changes(threadId: thread.id.id, turn: turn))
      case nil: model.open(link: url)
      }
      return true
    }

    func toggle(_ id: String) {
      if opened.remove(id) == nil {
        opened.insert(id)
        if !id.hasPrefix("work:") { Task { await thread.loadOutput(of: id) } }
      }
      followsEnd = false
      refresh()
    }

    func studio(_ step: String) {
      switch step {
      case "top":  // As a person would, so it also loads older history.
        knownEnd = end
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
      case "end": followsEnd = true; scrollToEnd()
      case "open":
        for case .work(let id, let entries, _, _) in blocks where !opened.contains(id) {
          toggle(id)
          if let command = entries.first(where: { if case .command = $0.content { true } else { false } }) { toggle(command.id) }
        }
      case "scroll": Studio.measureScroll(scroll)
      case "size": print("characters", text.textStorage?.length ?? 0, "height", Int(text.frame.height), "blocks", blocks.count)
      default: print("unknown transcript step \(step)")
      }
    }
  }
}

final class TranscriptTextView: NSTextView {
  private var originX = 0.0

  static func make() -> TranscriptTextView {
    let (storage, layout) = (NSTextStorage(), ChipLayoutManager())
    let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    let view = TranscriptTextView(frame: .zero, textContainer: container)
    view.isEditable = false
    view.isSelectable = true
    view.drawsBackground = false
    view.textContainerInset = NSSize(width: 0, height: 16)
    view.autoresizingMask = .width
    view.isVerticallyResizable = false
    view.usesFindBar = true
    view.isIncrementalSearchingEnabled = true
    // Links keep the colours they are drawn with.
    view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
    view.setAccessibilityLabel("Transcript")
    return view
  }

  func place(column: Double, x: Double) {
    if originX != x {
      originX = x
      invalidateTextContainerOrigin()
      needsDisplay = true
    }
    if textContainer?.size.width != CGFloat(column) {
      textContainer?.size.width = column
      fit()
    }
  }

  override var textContainerOrigin: NSPoint { NSPoint(x: originX, y: textContainerInset.height) }

  /// Makes the view exactly as tall as its text.
  func fit() {
    guard let layoutManager, let textContainer else { return }
    layoutManager.ensureLayout(for: textContainer)
    let height = ceil(layoutManager.usedRect(for: textContainer).height + 2 * textContainerInset.height)
    if frame.height != height { setFrameSize(NSSize(width: superview?.bounds.width ?? frame.width, height: height)) }
  }

  func top(ofCharacter index: Int) -> Double {
    guard let layoutManager, index < layoutManager.numberOfGlyphs else { return 0 }
    return layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: index), effectiveRange: nil).minY + textContainerInset.height
  }

  /// Copies text only: the reading colours and sizes would look wrong anywhere else.
  override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

  func studio(_ step: String) { (delegate as? TranscriptView.Coordinator)?.studio(step) }
}
