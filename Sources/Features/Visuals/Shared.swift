import AppKit
import O2Core
import T3Kit

/// What the views in a thread need from the app. They stand outside SwiftUI's environment, so an
/// overlay hands the model over.
enum Visuals {
  static weak var app: AppModel?

  static func server(_ thread: ThreadModel) -> Server? { app?.server(thread.id.server) }

  /// A signed address for something the server keeps.
  static func asset(_ resource: JSON, for thread: ThreadModel) async throws -> (url: URL, reply: JSON) {
    guard let server = server(thread), let connection = server.connection else { throw Refusal("Not connected to the server.") }
    let reply = try await connection.call("assets.createUrl", ["resource": resource], limit: .seconds(30))
    guard let path = reply["relativeUrl"]?.string, path.hasPrefix("/api/assets/"), let url = URL(string: path, relativeTo: server.session.server.base) else {
      throw Refusal("The server gave no address for it.")
    }
    return (url.absoluteURL, reply)
  }

  /// A web link from a page or app. A test run opens nothing on the person's screen.
  static func open(_ link: String, outside: Bool = false) {
    guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
    guard !AppModel.isStudio else { return print("visuals: would open \(url.absoluteString)") }
    if outside { NSWorkspace.shared.open(url) } else { app?.open(link: url) }
  }
}

/// The measured heights of pages, so a thread opens at the size it had (T3's htmlRenderHeights.ts).
enum Heights {
  private static let key = "visuals.heights"
  private static let limit = 200
  private static var saved: [String: Double] = [:]
  private static var order: [String] = []
  private static var isRead = false

  static func name(_ environment: String, _ attachment: String, _ width: Double) -> String {
    JSON.array([.string(environment), .string(attachment), .number(width.rounded())]).serialized()
  }

  private static func read() {
    guard !isRead else { return }
    isRead = true
    guard !AppModel.isStudio else { return }
    for entry in UserDefaults.standard.array(forKey: key) as? [[Any]] ?? [] {
      if let name = entry.first as? String, let height = entry.last as? Double {
        order.append(name)
        saved[name] = height
      }
    }
  }

  static func get(_ name: String) -> Double? {
    read()
    return saved[name]
  }

  static func remember(_ name: String, _ height: Double) {
    read()
    let height = Render.clampFit(height)
    if saved[name] == height { return }
    order.removeAll { $0 == name }
    order.append(name)
    saved[name] = height
    while order.count > limit { saved[order.removeFirst()] = nil }
    if !AppModel.isStudio { UserDefaults.standard.set(order.map { [$0, saved[$0] ?? 0] }, forKey: key) }
  }
}
