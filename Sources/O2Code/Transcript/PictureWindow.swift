import AppKit

/// Shows a picture from a message on its own, as large as it is or as the screen allows. The arrow
/// keys go to the others of that message.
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
    let panel = window ?? Panel(contentRect: .zero, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
    window = panel
    panel.title = pictures.count > 1 ? "\(name) (\(index + 1) of \(pictures.count))" : name
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = .fullScreenAuxiliary
    let view = NSImageView(image: image)
    view.imageScaling = .scaleProportionallyUpOrDown
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    view.setAccessibilityLabel(name)
    panel.contentView = view
    panel.setContentSize(size)
    panel.contentAspectRatio = image.size
    if isNew { panel.center() }
    panel.makeKeyAndOrderFront(nil)
  }

  /// Closes with Escape and Space, like Quick Look.
  private final class Panel: NSPanel {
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
