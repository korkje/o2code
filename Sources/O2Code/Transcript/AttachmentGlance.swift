import AppKit
import O2Core
import QuickLookUI
import T3Kit

/// Shows a file that came with a message in Quick Look, which also opens, shares and saves it.
final class AttachmentGlance: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
  private static let shared = AttachmentGlance()
  private var file: NSURL?

  static func show(_ file: Entry.Attachment, of thread: ThreadModel, _ model: AppModel) {
    guard !AppModel.isStudio, let connection = model.server(thread.id.server)?.connection else { return }
    Task {
      do {
        guard let data = try await connection.asset(["_tag": "attachment", "attachmentId": .string(file.id)]) else { throw CocoaError(.fileNoSuchFile) }
        // A folder of its own, so the file keeps its name.
        let folder = FileManager.default.temporaryDirectory.appending(path: "o2code/attachments/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = (file.name as NSString).lastPathComponent
        let target = folder.appending(path: name.isEmpty || name.hasPrefix(".") ? "Attachment" : name)
        try data.write(to: target)
        shared.show(target)
      } catch {
        model.problem = "Couldn’t open \(file.name). \(error.localizedDescription)"
      }
    }
  }

  private func show(_ url: URL) {
    file = url as NSURL
    guard let panel = QLPreviewPanel.shared() else { return }
    panel.dataSource = self
    panel.delegate = self
    panel.reloadData()
    panel.makeKeyAndOrderFront(nil)
  }

  nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { MainActor.assumeIsolated { file == nil ? 0 : 1 } }
  nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { MainActor.assumeIsolated { file } }
}
