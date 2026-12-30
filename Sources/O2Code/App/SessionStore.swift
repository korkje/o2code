import Foundation
import T3Kit

/// A server the app is paired with.
struct SavedServer: Codable {
  var session: Session
  var name: String
  var isThisMac: Bool
}

/// Keeps the pairings between launches, in a file only this user can read.
///
/// The Keychain is the better home, but it ties an item to the app's signature. Until builds are
/// signed with a fixed identity, macOS would ask for permission after every rebuild.
struct SessionStore {
  let url: URL

  static let standard = SessionStore(
    url: .applicationSupportDirectory.appending(path: "o2code/session.json"))

  func load() -> [SavedServer] {
    guard let data = try? Data(contentsOf: url) else { return [] }
    if let servers = try? JSONDecoder().decode([SavedServer].self, from: data) { return servers }
    // The first version kept a single session.
    guard let session = try? JSONDecoder().decode(Session.self, from: data) else { return [] }
    return [SavedServer(session: session, name: session.server.base.host() ?? "T3", isThisMac: LocalT3.isLoopback(session.server.base))]
  }

  func save(_ servers: [SavedServer]) throws {
    let files = FileManager.default
    try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    // Written beside the old file with its final permissions, then swapped in, so the tokens are
    // never readable by others and a failure leaves the old file whole.
    let next = url.appendingPathExtension("new")
    try? files.removeItem(at: next)
    guard files.createFile(atPath: next.path, contents: try JSONEncoder().encode(servers), attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown) }
    guard rename(next.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
  }
}
