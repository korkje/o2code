import Foundation
import O2Core
import SwiftUI
import T3Kit

struct OfflineError: LocalizedError {
  let machine: String
  var errorDescription: String? { "\(machine) is offline." }
}

/// What a server can do with issues. `nil` capabilities mean it has not answered yet.
struct Abilities: Equatable {
  var issues: Bool
  var linkedThreads: Bool
}

/// The one way to the trackers. A studio run puts made-up answers here, so nothing reaches a real one.
@Observable final class Tracking {
  static let shared = Tracking()
  typealias Answering = (_ method: String, _ input: JSON, _ server: Server) async throws -> JSON

  @ObservationIgnored var madeUp: Answering?
  /// Bumped when the made-up answers change, so views read again.
  var generation = 0
  private var abilities = [String: (connection: ObjectIdentifier, abilities: Abilities)]()
  /// Each server's standalone trackers and bindings, which Linear links need.
  private(set) var connections = [String: JSON]()

  func call(_ method: String, _ input: JSON = [:], on server: Server?) async throws -> JSON {
    guard let server else { throw OfflineError(machine: "This machine") }
    if let madeUp { return try await madeUp(method, input, server) }
    guard let connection = server.connection, !server.isOffline else { throw OfflineError(machine: server.name) }
    return try await connection.call(method, input, limit: .seconds(60))
  }

  func abilities(of server: Server) -> Abilities? { abilities[server.id]?.abilities }

  /// An old server says nothing about issues, which counts as not having them.
  @discardableResult func readAbilities(of server: Server) async -> Abilities? {
    guard let connection = server.connection else { return abilities(of: server) }
    if let known = abilities[server.id], known.connection == ObjectIdentifier(connection) { return known.abilities }
    guard let config = try? await call("server.getConfig", on: server) else { return abilities(of: server) }
    let capabilities = config["environment"]?["capabilities"] ?? .null
    let found = Abilities(issues: capabilities.has("issues"), linkedThreads: capabilities.has("issueLinkedThreads"))
    abilities[server.id] = (ObjectIdentifier(connection), found)
    return found
  }

  func readConnections(of server: Server) async {
    if let answer = try? await call("issueTrackers.list", on: server) { connections[server.id] = answer }
  }

  /// Studio runs change what a server says it can do.
  func forget() {
    abilities = [:]
    connections = [:]
    generation += 1
  }
}

/// What a comment or a new issue holds until it is sent, kept over restarts.
@Observable final class Drafts {
  static let shared = Drafts(stored: AppModel.isStudio ? nil : UserDefaults.standard)

  struct Comment: Codable, Equatable {
    var body = ""
    var audience = "internal"
    var posting = false
  }

  struct New: Codable, Equatable {
    var project = ""
    var title = ""
    var body = ""
    var labels: [String] = []
    var assignees: [String] = []
    var isEmpty: Bool { title.isEmpty && body.isEmpty && labels.isEmpty && assignees.isEmpty }
  }

  struct Edit: Codable, Equatable {
    var title: String?
    var body: String?
  }

  private struct Saved: Codable {
    var comments: [String: Comment] = [:]
    var new: New = New()
    var edits: [String: Edit] = [:]
  }

  @ObservationIgnored private let stored: UserDefaults?
  private var saved: Saved { didSet { write() } }

  init(stored: UserDefaults?) {
    self.stored = stored
    saved = stored?.data(forKey: "issues.drafts").flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    // Whatever was on its way when the app closed is a draft again.
    for key in saved.comments.keys { saved.comments[key]?.posting = false }
  }

  private func write() {
    guard let stored, let data = try? JSONEncoder().encode(saved) else { return }
    stored.set(data, forKey: "issues.drafts")
  }

  static func key(_ server: String, _ url: String) -> String { "\(server) \(url)" }

  subscript(comment key: String) -> Comment {
    get { saved.comments[key] ?? Comment() }
    set { saved.comments[key] = newValue == Comment() ? nil : newValue }
  }

  subscript(edit key: String) -> Edit {
    get { saved.edits[key] ?? Edit() }
    set { saved.edits[key] = newValue == Edit() ? nil : newValue }
  }

  var new: New {
    get { saved.new }
    set { saved.new = newValue }
  }

  /// The comment to send, locked until it has been. Nil while one is on its way or there is nothing to say.
  func beginPost(_ key: String) -> Comment? {
    var draft = self[comment: key]
    guard !draft.posting, !draft.body.allSatisfy(\.isWhitespace) else { return nil }
    draft.posting = true
    self[comment: key] = draft
    return draft
  }

  /// Clears what was sent; a failure keeps it to try again.
  func finishPost(_ key: String, sent: Bool) {
    var draft = self[comment: key]
    draft.posting = false
    self[comment: key] = sent ? Comment() : draft
  }
}

extension Server {
  /// A lost server still holds the connection it is retrying with, so its status is what tells.
  var isOffline: Bool {
    if case .offline = status { true } else { connection == nil }
  }
}
