import AppKit
import O2Core

/// What leaves the app. A test run keeps off the person's clipboard and never brings Finder up.
enum Outside {
  static func copy(_ text: String) {
    guard !AppModel.isStudio else { return print("would copy:", text) }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  static func reveal(_ path: String) {
    guard !AppModel.isStudio else { return print("would show in Finder:", path) }
    NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
  }
}
