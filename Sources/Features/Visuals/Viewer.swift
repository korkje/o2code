import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The larger window a diagram, page or film opens in. There is one, and what opens next takes it.
/// A test run draws its contents instead of ordering it in.
final class Viewer: NSObject, NSWindowDelegate {
  private(set) static var current: Viewer?
  let window: NSWindow
  private var closed: () -> Void = {}

  private override init() {
    window = Panel(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
    super.init()
    window.isReleasedWhenClosed = false
    window.collectionBehavior = .fullScreenPrimary
    window.delegate = self
    window.center()
  }

  /// Closes with Escape.
  private final class Panel: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }
  }

  @discardableResult
  static func show(_ title: String, _ content: some View, closed: @escaping () -> Void = {}) -> Viewer {
    let viewer = current ?? Viewer()
    viewer.closed()
    viewer.closed = closed
    current = viewer
    viewer.window.title = title
    let host = NSHostingView(rootView: content.frame(maxWidth: .infinity, maxHeight: .infinity))
    host.sizingOptions = []
    host.frame = NSRect(origin: .zero, size: viewer.window.contentLayoutRect.size)
    viewer.window.contentView = host
    if !AppModel.isStudio { viewer.window.makeKeyAndOrderFront(nil) }
    return viewer
  }

  static func close() {
    current?.finish()
    current?.window.close()
  }

  private func finish() {
    let closed = closed
    self.closed = {}
    closed()
    // Lets go of the page or the film as well.
    window.contentView = nil
    if Self.current === self { Self.current = nil }
  }

  func windowWillClose(_ notification: Notification) { finish() }

  static func drawing(_ kind: Drawer.Kind, _ source: String, _ picture: Drawer.Picture) {
    let title = kind == .math ? "Formula" : "Diagram"
    show(title, DrawingViewer(kind: kind, source: source, title: title, picture: picture))
  }

  static func images(_ images: [Render.Image], at index: Int) {
    show(images[index].name, ImageViewer(images: images, index: index))
  }
}

/// The floating zoom buttons of the larger window, with whatever else it offers.
struct ViewerBar<More: View>: View {
  @Binding var zoom: Double
  let range: ClosedRange<Double>
  @ViewBuilder var more: More

  var body: some View {
    HStack(spacing: 12) {
      Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom = max(range.lowerBound, zoom - 0.25) }
        .keyboardShortcut("-").disabled(zoom <= range.lowerBound)
      Button("\(Int((zoom * 100).rounded()))%") { zoom = 1 }.keyboardShortcut("0").help("Actual size").monospacedDigit().frame(minWidth: 44)
      Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom = min(range.upperBound, zoom + 0.25) }
        .keyboardShortcut("+").disabled(zoom >= range.upperBound)
      more
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .glassEffect()
    .padding(12)
  }
}

private struct DrawingViewer: View {
  let kind: Drawer.Kind
  let source: String
  let title: String
  @State var picture: Drawer.Picture
  @State private var zoom = 1.0
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    GeometryReader { area in
      // At 100% it fills the window, though a small one is at most doubled.
      let fit = min(2, (area.size.width - 40) / picture.size.width, (area.size.height - 80) / picture.size.height)
      let size = CGSize(width: max(1, picture.size.width * fit * zoom), height: max(1, picture.size.height * fit * zoom))
      ScrollView([.horizontal, .vertical]) {
        Image(nsImage: picture.image).resizable().frame(width: size.width, height: size.height)
          .accessibilityLabel(title).accessibilityValue(source)
          .frame(minWidth: area.size.width, minHeight: area.size.height)
      }
    }
    .overlay(alignment: .bottom) {
      ViewerBar(zoom: $zoom, range: 0.5...4) {
        Divider().frame(height: 14)
        Button("Copy Picture", systemImage: "photo.on.rectangle") { Copy.picture(picture) }.help("Copy picture")
        Button("Copy Source", systemImage: "doc.on.doc") { Copy.text(source) }.help("Copy source")
        Button("Save…", systemImage: "square.and.arrow.down") {
          Saving.save(Copy.png(picture) ?? Data(), as: "\(title).png", over: Viewer.current?.window)
        }.help("Save as a picture")
      }
    }
    // Drawn again when light turns to dark, or what it is shown on would hide it.
    .task(id: scheme) {
      if case .picture(let made) = await Drawer.shared.draw(.init(kind: kind, source: source, isDark: scheme == .dark)) { picture = made }
    }
  }
}

private struct ImageViewer: View {
  let images: [Render.Image]
  @State var index: Int
  @State private var image: NSImage?
  @State private var failed = false
  @State private var zoom = 1.0

  var body: some View {
    GeometryReader { area in
      ScrollView([.horizontal, .vertical]) {
        Group {
          if let image {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
              .frame(width: max(1, (area.size.width - 40) * zoom), height: max(1, (area.size.height - 80) * zoom))
              .accessibilityLabel(images[index].name)
          } else if failed {
            ContentUnavailableView("Couldn’t Load the Picture", systemImage: "photo")
          } else {
            ProgressView().controlSize(.small)
          }
        }
        .frame(minWidth: area.size.width, minHeight: area.size.height)
      }
    }
    .overlay(alignment: .bottom) {
      ViewerBar(zoom: $zoom, range: 0.5...4) {
        if images.count > 1 {
          Divider().frame(height: 14)
          Button("Previous Picture", systemImage: "chevron.left") { index = (index + images.count - 1) % images.count }.keyboardShortcut(.leftArrow, modifiers: [])
          Button("Next Picture", systemImage: "chevron.right") { index = (index + 1) % images.count }.keyboardShortcut(.rightArrow, modifiers: [])
        }
      }
    }
    .task(id: index) {
      (image, failed, zoom) = (nil, false, 1)
      Viewer.current?.window.title = images[index].name
      let data = await Self.data(images[index].src)
      image = data.flatMap(NSImage.init(data:))
      failed = image == nil
    }
  }

  /// A picture inside the page, or one it showed from the web.
  private static func data(_ src: String) async -> Data? {
    if src.lowercased().hasPrefix("data:"), let comma = src.firstIndex(of: ",") {
      let body = String(src[src.index(after: comma)...])
      return src[..<comma].hasSuffix(";base64") ? Data(base64Encoded: body, options: .ignoreUnknownCharacters) : body.removingPercentEncoding.map { Data($0.utf8) }
    }
    guard let url = URL(string: src), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
    return try? await URLSession(configuration: .ephemeral).data(from: url).0
  }
}

/// Writing what a page or app hands over. A test run writes to a folder of its own.
enum Saving {
  private static var studioFolder: URL { URL.temporaryDirectory.appending(path: "o2code-studio-visuals") }

  static func save(_ data: Data, as name: String, over window: NSWindow?) {
    guard !AppModel.isStudio, let window else {
      let url = studioFolder.appending(path: name)
      try? FileManager.default.createDirectory(at: studioFolder, withIntermediateDirectories: true)
      try? data.write(to: url)
      return print("visuals: saved \(data.count) bytes to \(url.path)")
    }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = name
    panel.beginSheetModal(for: window) { response in
      guard response == .OK, let url = panel.url else { return }
      do { try data.write(to: url) } catch { NSApp.presentError(error) }
    }
  }

  /// A name no file has yet, so nothing is overwritten.
  nonisolated static func free(_ name: String, in folder: URL) -> URL {
    let visible = String(name.drop { $0 == "." })
    let name = visible.isEmpty ? "download" : visible
    let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
    var url = folder.appending(path: name)
    var number = 2
    while FileManager.default.fileExists(atPath: url.path) {
      url = folder.appending(path: ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)")
      number += 1
    }
    return url
  }

  /// Into Downloads, marked as coming from outside, as a browser does.
  static func download(_ data: Data, as name: String) throws {
    let folder = AppModel.isStudio ? studioFolder : URL.downloadsDirectory
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var url = free(name, in: folder)
    try data.write(to: url, options: .withoutOverwriting)
    var values = URLResourceValues()
    values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
    try? url.setResourceValues(values)
    if AppModel.isStudio { print("visuals: saved \(data.count) bytes to \(url.path)") }
  }
}
