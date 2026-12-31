import AppKit

/// One row of a side by side diff, by the lines of the file it holds.
nonisolated struct Pair: Equatable {
  var old: Int?
  var new: Int?
}

nonisolated extension Patch {
  /// Removed lines stand beside the added ones that took their place, in order; the rest is on both sides.
  func pairs() -> [Pair] {
    var rows = [Pair](), removed = [Int](), added = [Int](), notes = [Int]()
    func flush() {
      for i in 0..<max(removed.count, added.count) {
        rows.append(Pair(old: i < removed.count ? removed[i] : nil, new: i < added.count ? added[i] : nil))
      }
      rows += notes.map { Pair(old: $0, new: $0) }
      (removed, added, notes) = ([], [], [])
    }
    for (index, line) in lines.enumerated() {
      switch (line.before, line.after) {
      case (_?, nil): removed.append(index)
      case (nil, _?): added.append(index)
      // "No newline at end of file" comes between the two halves of a change and does not end it.
      case (nil, nil) where line.text.hasPrefix("\\"): notes.append(index)
      default:
        flush()
        rows.append(Pair(old: index, new: index))
      }
    }
    flush()
    return rows
  }
}

/// What one pane of a side by side diff shows.
nonisolated struct Column {
  let old: Bool
  let lines: [Int?]
}

/// The diff's text, once across or as two panes that scroll together.
final class DiffPanes: NSView {
  private(set) var scrolls: [NSScrollView] = []
  private let divider = NSBox()
  private var syncing = false
  var texts: [DiffTextView] { scrolls.compactMap { $0.documentView as? DiffTextView } }

  /// Makes the panes anew when the number of them changes, and says whether it did.
  func arrange(split: Bool) -> Bool {
    guard scrolls.count != (split ? 2 : 1) else { return false }
    NotificationCenter.default.removeObserver(self)
    subviews.forEach { $0.removeFromSuperview() }
    scrolls = (0..<(split ? 2 : 1)).map { _ in Self.pane(wraps: !split) }
    scrolls.forEach(addSubview)
    if split {
      divider.boxType = .separator
      addSubview(divider)
      (texts[0].twin, texts[1].twin) = (texts[1], texts[0])
    }
    for scroll in scrolls {
      scroll.contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                             object: scroll.contentView)
    }
    needsLayout = true
    layoutSubtreeIfNeeded()
    return true
  }

  private static func pane(wraps: Bool) -> NSScrollView {
    let scroll = NSScrollView()
    let text = DiffTextView(usingTextLayoutManager: false)
    text.minSize = .zero
    text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    text.isVerticallyResizable = true
    text.isHorizontallyResizable = !wraps
    text.autoresizingMask = wraps ? .width : []
    text.textContainer?.widthTracksTextView = wraps
    // Side by side a line stays one line, so both sides keep the same rows.
    text.textContainer?.size = NSSize(width: wraps ? 0 : CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    text.isEditable = false
    text.usesFindBar = true
    text.drawsBackground = false
    text.layoutManager?.allowsNonContiguousLayout = true
    text.textContainerInset = NSSize(width: 6, height: 8)
    text.setAccessibilityLabel("File changes")
    scroll.documentView = text
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = !wraps
    scroll.autohidesScrollers = true
    return scroll
  }

  override func layout() {
    super.layout()
    let half = ((bounds.width - 1) / 2).rounded(.down)
    for (index, scroll) in scrolls.enumerated() {
      let frame = scrolls.count == 1 ? bounds
        : NSRect(x: index == 0 ? 0 : half + 1, y: 0, width: index == 0 ? half : bounds.width - half - 1, height: bounds.height)
      guard scroll.frame != frame else { continue }
      scroll.frame = frame
      if let text = scroll.documentView as? DiffTextView {
        if text.isHorizontallyResizable { text.minSize = scroll.contentSize; text.sizeToFit() }
        else { text.setFrameSize(NSSize(width: scroll.contentSize.width, height: text.frame.height)) }
      }
    }
    divider.frame = NSRect(x: half, y: 0, width: 1, height: bounds.height)
  }

  @objc private func scrolled(_ note: Notification) {
    guard !syncing, let moved = note.object as? NSClipView else { return }
    syncing = true
    defer { syncing = false }
    for scroll in scrolls where scroll.contentView !== moved {
      var bounds = scroll.contentView.bounds
      bounds.origin = moved.bounds.origin
      let origin = scroll.contentView.constrainBoundsRect(bounds).origin
      if origin != scroll.contentView.bounds.origin {
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
      }
    }
    // The cards stay in view while the code moves sideways under them.
    texts.forEach { $0.needsLayout = true }
  }
}
