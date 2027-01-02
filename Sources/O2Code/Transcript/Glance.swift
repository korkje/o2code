import AppKit
import O2Core
import QuickLookUI
import T3Kit

/// Shows pictures and files of a conversation in Quick Look, which also zooms, opens, shares and saves them.
final class Glance: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
  /// Something to show, and where it stands on the screen now, which it grows out of and goes back to.
  nonisolated final class Item: NSObject, QLPreviewItem, @unchecked Sendable {
    let previewItemURL: URL?
    let previewItemTitle: String?
    let image: NSImage?
    let place: @MainActor () -> NSRect?

    init(_ url: URL, title: String, image: NSImage? = nil, place: @escaping @MainActor () -> NSRect? = { nil }) {
      (previewItemURL, previewItemTitle, self.image, self.place) = (url, title, image, place)
    }
  }

  private static let shared = Glance()
  private var items: [Item] = []

  static func show(_ items: [Item], at index: Int = 0) {
    guard items.indices.contains(index) else { return }
    if AppModel.isStudio {
      for (number, item) in items.enumerated() {
        print("glance\(number == index ? "*" : ""):", item.previewItemTitle ?? "", item.previewItemURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false, item.place() ?? .zero)
      }
      return
    }
    guard let panel = QLPreviewPanel.shared() else { return }
    shared.items = items
    panel.dataSource = shared
    panel.delegate = shared
    panel.reloadData()
    panel.currentPreviewItemIndex = index
    panel.makeKeyAndOrderFront(nil)
  }

  static func show(_ file: Entry.Attachment, of thread: ThreadModel, _ model: AppModel) {
    guard !AppModel.isStudio, let connection = model.server(thread.id.server)?.connection else { return }
    Task {
      do {
        guard let data = try await connection.asset(["_tag": "attachment", "attachmentId": .string(file.id)]) else { throw CocoaError(.fileNoSuchFile) }
        show([Item(try keep(data, as: file.name), title: file.name)])
      } catch {
        model.problem = "Couldn’t open \(file.name). \(error.localizedDescription)"
      }
    }
  }

  /// Quick Look reads files. Each gets a folder of its own, so it keeps its name.
  static func keep(_ data: Data, as name: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "o2code/attachments/\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let name = (name as NSString).lastPathComponent
    let target = folder.appending(path: name.isEmpty || name.hasPrefix(".") ? "Attachment" : name)
    try data.write(to: target)
    return target
  }

  nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { MainActor.assumeIsolated { items.count } }
  nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { MainActor.assumeIsolated { items[safe: index] } }

  nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
    nonisolated(unsafe) let item = item
    return MainActor.assumeIsolated { (item as? Item)?.place() ?? .zero }
  }

  nonisolated func previewPanel(_ panel: QLPreviewPanel!, transitionImageFor item: (any QLPreviewItem)!, contentRect: UnsafeMutablePointer<NSRect>!) -> Any! {
    nonisolated(unsafe) let item = item
    nonisolated(unsafe) var image: NSImage?
    MainActor.assumeIsolated { image = (item as? Item)?.image }
    return image
  }
}
