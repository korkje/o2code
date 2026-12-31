import AppKit
import O2Core
import SwiftUI

/// A diagram or formula in the thread: its picture, or its source when that is what was asked for or
/// what there is.
struct DrawingView: View {
  let kind: Drawer.Kind
  let source: String
  let item: InlineItem
  @Environment(\.colorScheme) private var scheme
  @State private var outcome: Drawer.Outcome?
  @State private var isNear = false
  @State private var showsSource = false
  @State private var width = 0.0

  private var key: Drawer.Key { .init(kind: kind, source: source, isDark: scheme == .dark) }
  private var noun: String { kind == .math ? "Formula" : "Diagram" }

  private struct Request: Equatable {
    var key: Drawer.Key
    var isNear: Bool
  }

  var body: some View {
    content
      // The room there is, not what the picture takes, so it can shrink with the column.
      .frame(minWidth: 0, maxWidth: .infinity)
      .padding(.vertical, 4)
      .fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGSize.self, of: \.size) { size in
        width = size.width
        if size.height > 0, outcome != nil || showsSource { item.height = size.height }
      }
      .background(Near { isNear = $0 <= 1 })
      .task(id: Request(key: key, isNear: isNear)) {
        // A picture that is made already shows without waiting to be near.
        if let known = Drawer.shared.done[key] { return outcome = known }
        if isNear { outcome = await Drawer.shared.draw(key) }
      }
  }

  @ViewBuilder private var content: some View {
    if showsSource {
      SourceView(source: source).contextMenu { menu(nil) }
    } else {
      switch outcome ?? Drawer.shared.done[key] {
      case .picture(let picture): drawing(picture)
      case .broken(let reason): broken(reason)
      case nil:
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: max(40, item.height - 8)).accessibilityLabel("Drawing \(noun.lowercased())")
      }
    }
  }

  private func drawing(_ picture: Drawer.Picture) -> some View {
    let scale = width > 0 ? min(1, width / max(1, picture.size.width)) : 1
    return Button {
      Viewer.drawing(kind, source, picture)
    } label: {
      Image(nsImage: picture.image).resizable().frame(width: picture.size.width * scale, height: picture.size.height * scale)
    }
    .buttonStyle(.plain)
    .frame(minWidth: 0, maxWidth: .infinity)
    .help("Open larger")
    .accessibilityLabel(noun)
    .accessibilityValue(source)
    .accessibilityHint("Opens larger")
    .contextMenu { menu(picture) }
  }

  private func broken(_ reason: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      SourceView(source: source)
      Label("Couldn’t draw this \(noun.lowercased()): \(reason)", systemImage: "exclamationmark.triangle")
        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contextMenu { menu(nil) }
  }

  @ViewBuilder private func menu(_ picture: Drawer.Picture?) -> some View {
    if let picture {
      Button("Open Larger") { Viewer.drawing(kind, source, picture) }
    }
    Button("Copy Source") { Copy.text(source) }
    if let picture { Button("Copy Picture") { Copy.picture(picture) } }
    if case .picture = outcome {
      Button(showsSource ? "Show \(noun)" : "Show Source") { showsSource.toggle() }
    }
  }
}

/// Source as code, which is also what a broken one shows as.
struct SourceView: View {
  let source: String

  var body: some View {
    Text(source.trimmingCharacters(in: .newlines))
      .font(.system(size: 13, design: .monospaced))
      .textSelection(.enabled)
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
  }
}

/// What goes on the clipboard. A test run leaves the person's clipboard alone.
enum Copy {
  static func text(_ text: String) {
    guard !AppModel.isStudio else { return print("visuals: would copy \(text.count) characters") }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  /// Twice the size, for apps that take no vector pictures.
  static func png(_ picture: Drawer.Picture) -> Data? {
    let size = picture.size
    guard let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    picture.image.draw(in: NSRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
  }

  static func picture(_ picture: Drawer.Picture) {
    guard !AppModel.isStudio else { return print("visuals: would copy a picture, \(png(picture)?.count ?? 0) bytes of PNG") }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.declareTypes([.pdf, .png], owner: nil)
    NSPasteboard.general.setData(picture.pdf, forType: .pdf)
    png(picture).map { _ = NSPasteboard.general.setData($0, forType: .png) }
  }
}
