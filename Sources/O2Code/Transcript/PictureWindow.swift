import AppKit

/// Shows a picture from a message on its own, as large as it is or as the screen allows. The arrow
/// keys go to the others of that message. Pinching, a double click and ⌘+ and ⌘− go closer.
enum PictureWindow {
  private static var window: NSPanel?

  private static var pictures: [(image: NSImage, name: String)] = []
  private static var index = 0

  static func show(_ pictures: [(NSImage, String)], at index: Int) {
    guard pictures.indices.contains(index) else { return }
    (self.pictures, self.index) = (pictures, index)
    show(isNew: true)
  }

  private static func step(_ by: Int) {
    guard pictures.indices.contains(index + by) else { return }
    index += by
    show(isNew: false)
  }

  private static func show(isNew: Bool) {
    let (image, name) = pictures[index]
    let screen = NSApp.keyWindow?.screen ?? NSScreen.main
    let limit = screen.map { NSSize(width: $0.visibleFrame.width * 0.85, height: $0.visibleFrame.height * 0.85) } ?? image.size
    let scale = min(1, limit.width / max(image.size.width, 1), limit.height / max(image.size.height, 1))
    let size = NSSize(width: max(200, image.size.width * scale), height: max(120, image.size.height * scale))
    let panel = window ?? Panel(contentRect: .zero, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
    window = panel
    panel.title = pictures.count > 1 ? "\(name) (\(index + 1) of \(pictures.count))" : name
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = .fullScreenAuxiliary
    // The shape of the picture before would hold back the size of this one.
    panel.contentResizeIncrements = NSSize(width: 1, height: 1)
    panel.setContentSize(size)
    panel.contentView = Zoom(image: image, name: name, size: size)
    panel.contentAspectRatio = size
    panel.makeFirstResponder(panel.contentView)
    if isNew { panel.center() }
    panel.makeKeyAndOrderFront(nil)
  }

  /// For a test: what the window shows.
  static func studio(zoom: Double) -> NSBitmapImageRep? {
    guard let view = window?.contentView as? Zoom else { return nil }
    if zoom != 1 { view.go(to: zoom) }
    print("picture:", window?.title ?? "", view.frame.size, "zoom", view.magnification)
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: image)
    return image
  }

  /// The picture, filling the window until someone goes closer.
  private final class Zoom: NSScrollView {
    init(image: NSImage, name: String, size: NSSize) {
      super.init(frame: NSRect(origin: .zero, size: size))
      let view = NSImageView(image: image)
      view.imageScaling = .scaleProportionallyUpOrDown
      view.setAccessibilityLabel(name)
      view.frame = NSRect(origin: .zero, size: size)
      contentView = Centered()
      documentView = view
      automaticallyAdjustsContentInsets = false
      drawsBackground = false
      hasHorizontalScroller = true
      hasVerticalScroller = true
      autohidesScrollers = true
      scrollerStyle = .overlay
      (allowsMagnification, minMagnification, maxMagnification) = (true, 1, 8)
      addGestureRecognizer({ $0.numberOfClicksRequired = 2; return $0 }(NSClickGestureRecognizer(target: self, action: #selector(doubleClick))))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func setFrameSize(_ size: NSSize) {
      super.setFrameSize(size)
      if magnification == 1 { documentView?.setFrameSize(contentSize) }
    }

    func go(to zoom: Double, at point: NSPoint? = nil) {
      let middle = NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
      setMagnification(min(maxMagnification, max(minMagnification, zoom)), centeredAt: point ?? middle)
      if magnification == 1 { documentView?.setFrameSize(contentSize) }
    }

    @objc private func doubleClick(_ click: NSClickGestureRecognizer) {
      go(to: magnification > 1 ? 1 : 2.5, at: click.location(in: documentView))
    }
  }

  /// Keeps a picture that is smaller than the window in the middle of it.
  private final class Centered: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
      var bounds = super.constrainBoundsRect(proposed)
      guard let document = documentView else { return bounds }
      if bounds.width > document.frame.width { bounds.origin.x = (document.frame.width - bounds.width) / 2 }
      if bounds.height > document.frame.height { bounds.origin.y = (document.frame.height - bounds.height) / 2 }
      return bounds
    }
  }

  /// Closes with Escape and Space, like Quick Look.
  private final class Panel: NSPanel {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard event.modifierFlags.contains(.command), let view = contentView as? Zoom else { return super.performKeyEquivalent(with: event) }
      switch event.charactersIgnoringModifiers {
      case "+", "=": view.go(to: view.magnification * 1.5)
      case "-": view.go(to: view.magnification / 1.5)
      case "0": view.go(to: 1)
      default: return super.performKeyEquivalent(with: event)
      }
      return true
    }

    override func cancelOperation(_ sender: Any?) { close() }
    override func keyDown(with event: NSEvent) { 
      switch event.specialKey {
      case .leftArrow, .upArrow: PictureWindow.step(-1)
      case .rightArrow, .downArrow: PictureWindow.step(1)
      default: if event.charactersIgnoringModifiers == " " { close() } else { super.keyDown(with: event) }
      }
    }
  }
}
