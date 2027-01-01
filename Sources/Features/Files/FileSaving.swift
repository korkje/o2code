import AppKit
import O2Core
import T3Kit

/// A file as the server serves it: its address, its bytes, and a copy saved on this Mac.
enum FileSaving {
  struct Unreachable: LocalizedError {
    var errorDescription: String? { "The file could not be accessed or read. It may be missing or inaccessible." }
  }

  /// As a `download` the server serves a file of any type, not only those it can preview.
  static func url(_ path: String, root: String, server: Server, connection: Connection, download: Bool = false) async throws -> URL {
    var resource: [String: JSON] = ["_tag": "draft-workspace-file", "cwd": .string(root), "path": .string(FileMenu.absolute(path, in: root))]
    if download { resource["disposition"] = "attachment" }
    let reply = try await connection.call("assets.createUrl", ["resource": .object(resource)])
    guard let relative = reply["relativeUrl"]?.string, let url = URL(string: relative, relativeTo: server.session.server.base) else { throw Unreachable() }
    return url.absoluteURL
  }

  static func data(_ path: String, root: String, server: Server, connection: Connection) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(from: url(path, root: root, server: server, connection: connection, download: true))
    guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 300 else { throw Unreachable() }
    return data
  }

  /// T3's Save file, which also fetches a file from another machine.
  static func saveCopy(_ path: String, root: String, server: Server) {
    guard let window = NSApp.mainWindow ?? NSApp.keyWindow, let connection = server.connection else { return }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = (path as NSString).lastPathComponent
    panel.beginSheetModal(for: window) { response in
      guard response == .OK, let target = panel.url else { return }
      Task {
        do { try await data(path, root: root, server: server, connection: connection).write(to: target, options: .atomic) } catch {
          NSAlert(error: error).beginSheetModal(for: window, completionHandler: nil)
        }
      }
    }
  }
}
