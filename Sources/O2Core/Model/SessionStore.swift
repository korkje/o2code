import Foundation
import T3Kit

/// A server the app is paired with.
package struct SavedServer: Codable {
  package var session: Session
  package var name: String
  package var isThisMac: Bool
  /// What the person calls it, in place of its own name.
  package var nickname: String?
  package init(session: Session, name: String, isThisMac: Bool, nickname: String? = nil) {
    self.nickname = nickname
    self.session = session
    self.name = name
    self.isThisMac = isThisMac
  }
}

/// Keeps the pairings between launches, in a file only this user can read.
///
/// The Keychain is the better home, but it ties an item to the app's signature. Until builds are
/// signed with a fixed identity, macOS would ask for permission after every rebuild.
package struct SessionStore {
  package let url: URL
  package init(url: URL) { self.url = url }

  package static let standard = SessionStore(
    url: .applicationSupportDirectory.appending(path: "o2code/session.json"))

  package func load() -> [SavedServer] {
    guard let data = try? Data(contentsOf: url) else { return [] }
    if let servers = try? JSONDecoder().decode([SavedServer].self, from: data) { return servers }
    // The first version kept a single session.
    guard let session = try? JSONDecoder().decode(Session.self, from: data) else { return [] }
    return [SavedServer(session: session, name: session.server.base.host() ?? "T3", isThisMac: LocalT3.isLoopback(session.server.base))]
  }

  package func save(_ servers: [SavedServer]) throws {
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
