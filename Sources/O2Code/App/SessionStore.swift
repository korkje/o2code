import Foundation
import T3Kit

/// Keeps the pairing between launches, in a file only this user can read.
///
/// The Keychain is the better home, but it ties an item to the app's signature. Until builds are
/// signed with a fixed identity, macOS would ask for permission after every rebuild.
struct SessionStore {
  let url: URL

  static let standard = SessionStore(
    url: .applicationSupportDirectory.appending(path: "o2code/session.json"))

  func load() -> Session? {
    (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Session.self, from: $0) }
  }

  func save(_ session: Session) throws {
    let files = FileManager.default
    try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? files.removeItem(at: url)
    // Created with its final permissions, so the token is never readable by others.
    guard files.createFile(atPath: url.path, contents: try JSONEncoder().encode(session), attributes: [.posixPermissions: 0o600])
    else { throw CocoaError(.fileWriteUnknown) }
  }

  func clear() { try? FileManager.default.removeItem(at: url) }
}
