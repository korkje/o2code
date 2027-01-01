import AppKit
import O2Core

/// Lets a text open or fold with what is below sliding along. The text itself is at its new place at
/// once; pictures of how it was and is lie over it until they have arrived there.
final class FoldMove: NSView {
  /// What was on screen before the change.
  struct Before {
    let image: CGImage
    let seen: NSRect
    let height: Double
    let characters: [unichar]
  }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  static func before(_ scroll: NSScrollView, _ text: NSTextView) -> Before? {
    guard let paper = scroll.documentView, scroll.window != nil else { return nil }
    // One that is still under way gives way to the next.
    paper.subviews.filter { $0 is FoldMove }.forEach { $0.removeFromSuperview() }
    let seen = scroll.contentView.bounds
    guard let image = picture(of: paper, seen) else { return nil }
    return Before(image: image, seen: seen, height: text.frame.height, characters: characters(text))
  }

  static func run(from old: Before, _ scroll: NSScrollView, _ text: NSTextView, top: (Int) -> Double) {
    guard let paper = scroll.documentView else { return }
    let seen = scroll.contentView.bounds
    guard seen.size == old.seen.size, let start = Lines.commonEnd(old.characters, characters(text)) else { return }
    let grown = text.frame.height - old.height
    guard abs(grown) > 1 else { return }
    // Where what stays the same begins, now and before.
    let split = start < text.textStorage?.length ?? 0 ? top(start) : text.frame.height
    let was = split - grown
    let (upper, lower) = (seen.minY - old.seen.minY, (was - old.seen.minY) - (split - seen.minY))

    let move = FoldMove(frame: seen)
    move.wantsLayer = true
    move.layer?.masksToBounds = true
    // Its colours are those of the window, light or dark.
    move.appearance = text.effectiveAppearance
    var parts: [(CALayer, from: Double, to: Double)] = []
    let isCalm = Motion.isReduced || abs(upper) > seen.height
    if isCalm {
      parts = [(move.part(old.image, old.seen, cut: old.seen, at: 0), 0, 0)]
    } else if grown > 0 {
      // The rest as it was slides down and uncovers what opened.
      guard upper == 0, was < seen.maxY, split > seen.minY else { return }
      let rest = NSRect(x: seen.minX, y: max(was, seen.minY), width: seen.width, height: seen.maxY - max(was, seen.minY))
      parts = [(move.part(old.image, old.seen, cut: rest, at: rest.minY - seen.minY), 0, min(grown, rest.height))]
    } else {
      // The rest as it is now slides up over what folds.
      guard split < seen.maxY || upper != 0, was > old.seen.minY, let now = picture(of: paper, seen) else { return }
      let edge = min(max(split, seen.minY), seen.maxY)
      let above = NSRect(x: seen.minX, y: seen.minY, width: seen.width, height: edge - seen.minY)
      let below = NSRect(x: seen.minX, y: edge, width: seen.width, height: seen.maxY - edge)
      let gone = NSRect(x: seen.minX, y: edge, width: seen.width, height: max(0, old.seen.maxY - edge))
      parts = [
        (move.part(old.image, old.seen, cut: gone, at: edge - seen.minY), upper, 0),
        (move.part(now, seen, cut: above, at: 0), upper, 0),
        (move.part(now, seen, cut: below, at: edge - seen.minY), min(lower, below.height), 0),
      ]
    }
    paper.addSubview(move)

    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak move] in MainActor.assumeIsolated { move?.removeFromSuperview() } }
    for (layer, from, to) in parts {
      let change = CABasicAnimation(keyPath: isCalm ? "opacity" : "transform.translation.y")
      (change.fromValue, change.toValue) = isCalm ? (1, 0) : (from, to)
      change.duration = isCalm ? 0.15 : Motion.foldTime
      change.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.8, 0.35, 1)
      // It stays there until the view is gone, or the last frame would show the start again.
      (change.fillMode, change.isRemovedOnCompletion) = (.both, false)
      layer.add(change, forKey: "fold")
    }
    CATransaction.commit()
  }

  /// A piece of a picture on the colour of the page. `cut` is where it is in the text, `at` where it goes here.
  private func part(_ image: CGImage, _ place: NSRect, cut: NSRect, at y: Double) -> CALayer {
    let (frame, picture) = (CALayer(), CALayer())
    frame.frame = CGRect(x: 0, y: y, width: cut.width, height: cut.height)
    frame.masksToBounds = true
    effectiveAppearance.performAsCurrentDrawingAppearance { frame.backgroundColor = NSColor.textBackgroundColor.cgColor }
    picture.contents = image
    picture.frame = CGRect(x: place.minX - cut.minX, y: place.minY - cut.minY, width: place.width, height: place.height)
    frame.addSublayer(picture)
    layer?.addSublayer(frame)
    return frame
  }

  private static func picture(of view: NSView, _ rect: NSRect) -> CGImage? {
    guard rect.width > 0, rect.height > 0, let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
    view.cacheDisplay(in: rect, to: bitmap)
    return bitmap.cgImage
  }

  private static func characters(_ text: NSTextView) -> [unichar] {
    let words = text.string as NSString
    var all = [unichar](repeating: 0, count: words.length)
    words.getCharacters(&all, range: NSRange(location: 0, length: words.length))
    return all
  }
}
