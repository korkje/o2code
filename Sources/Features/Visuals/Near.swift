import AppKit
import SwiftUI

/// Tells how far a view is from what is on screen, in heights of the thread: zero when in sight.
/// Outside a scrolling thread it is always zero.
struct Near: NSViewRepresentable {
  let report: (Double) -> Void

  func makeNSView(context: Context) -> Probe { Probe(report: report) }
  func updateNSView(_ view: Probe, context: Context) {
    view.report = report
    view.later()
  }

  final class Probe: NSView {
    var report: (Double) -> Void
    private var last: Double?
    private var isDue = false

    init(report: @escaping (Double) -> Void) {
      self.report = report
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not archived") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self)
      guard window != nil else { return }
      if let scroll = enclosingScrollView {
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: clip)
        // The thread moves the views in it when text above them changes.
        var view: NSView? = self
        while let next = view, next !== clip {
          NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.frameDidChangeNotification, object: next)
          view = next.superview
        }
      }
      later()
    }

    @objc private func moved() { later() }

    /// Afterwards, so nothing changes in the middle of a layout.
    func later() {
      guard !isDue else { return }
      isDue = true
      Task { [weak self] in
        self?.isDue = false
        self?.measure()
      }
    }

    private func measure() {
      guard window != nil else { return }
      var distance = 0.0
      if let clip = enclosingScrollView?.contentView {
        let frame = convert(bounds, to: clip)
        let gap = max(0, frame.minY - clip.bounds.maxY, clip.bounds.minY - frame.maxY)
        distance = gap / max(1, clip.bounds.height)
      }
      guard distance != last else { return }
      last = distance
      report(distance)
    }
  }
}
