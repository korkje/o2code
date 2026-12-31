import AppKit
import O2Core
import SwiftUI

/// Holds a tab's web view in the panel, at the size, zoom and appearance the tab asks for.
struct PageHost: NSViewRepresentable {
  let tab: Tab
  let model: AppModel
  // Passed in, so that a change brings an update.
  let generation: Int
  let viewport: Viewport?
  let zoom: Double
  let appearance: BrowserPreferences.Appearance
  let isMarking: Bool

  func makeNSView(context: Context) -> PageContainer { PageContainer() }

  func updateNSView(_ container: PageContainer, context: Context) {
    container.show(tab, model: model, viewport: viewport, zoom: zoom, appearance: appearance, isMarking: isMarking)
  }
}

/// A narrow window shows the panel over the thread and keeps the column's one collapsed beside it,
/// so two of these can ask for the same web view. The one on screen holds it.
final class PageContainer: NSView {
  private static let all = NSHashTable<PageContainer>.weakObjects()

  private var tab: Tab?
  private var model: AppModel?
  private var viewport: Viewport?
  private var zoom = 1.0
  private var pageAppearance = BrowserPreferences.Appearance.system
  private var isMarking = false
  private var overlay: PickOverlay?

  override var isFlipped: Bool { true }

  private var isOnScreen: Bool { window != nil && !isHiddenOrHasHiddenAncestor && !visibleRect.intersection(bounds).isEmpty }

  func show(_ tab: Tab, model: AppModel, viewport: Viewport?, zoom: Double, appearance: BrowserPreferences.Appearance, isMarking: Bool) {
    Self.all.add(self)
    self.tab = tab
    self.model = model
    self.viewport = viewport
    self.zoom = zoom
    pageAppearance = appearance
    self.isMarking = isMarking
    arrange()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { return arrange() }
    // Gone from the window: whichever is left takes the page over.
    guard let view = tab?.view, view.superview === self else { return }
    Self.all.allObjects.first { $0 !== self && $0.window != nil && $0.tab === tab }?.arrange(taking: true)
  }

  private func arrange(taking: Bool = false) {
    guard let tab, let model else { return }
    for old in subviews where old is PageView && old !== tab.view { old.removeFromSuperview() }
    guard let view = tab.view else { return }
    if view.superview !== self {
      if !taking, !isOnScreen, (view.superview as? PageContainer)?.isOnScreen == true { return dropOverlay() }
      addSubview(view)
    }
    view.appearance = switch pageAppearance {
    case .system: nil
    case .light: NSAppearance(named: .aqua)
    case .dark: NSAppearance(named: .darkAqua)
    }
    // A size of its own gets an edge, so it is clear where the page ends.
    view.wantsLayer = true
    view.layer?.borderWidth = viewport == nil ? 0 : 1
    view.layer?.borderColor = NSColor.separatorColor.cgColor
    if isMarking {
      if overlay == nil || overlay?.tab !== tab {
        overlay?.removeFromSuperview()
        let new = PickOverlay(frame: view.frame)
        new.tab = tab
        new.model = model
        addSubview(new, positioned: .above, relativeTo: view)
        overlay = new
        DispatchQueue.main.async { [weak new] in new?.window?.makeFirstResponder(new) }
      }
    } else {
      dropOverlay()
    }
    needsLayout = true
  }

  private func dropOverlay() {
    guard let old = overlay else { return }
    let hadKeyboard = window?.firstResponder === old
    old.removeFromSuperview()
    overlay = nil
    if hadKeyboard { window?.makeFirstResponder(tab?.view) }
  }

  override func layout() {
    super.layout()
    if let view = tab?.view, view.superview !== self, isOnScreen, (view.superview as? PageContainer)?.isOnScreen != true { arrange() }
    guard let view = tab?.view, view.superview === self, bounds.width > 0, bounds.height > 0 else { return }
    let layout = Viewport.layout(viewport, zoom: zoom, in: bounds.size)
    if view.frame != layout.frame { view.frame = layout.frame }
    if abs(view.pageZoom - layout.pageZoom) > 0.0001 { view.pageZoom = layout.pageZoom }
    overlay?.frame = layout.frame
  }
}
