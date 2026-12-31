import Foundation
import O2Core
import Observation
import T3Kit

/// What the panes show and change. The servers hold the truth; this adds what is on its way to them.
@Observable final class Store {
  static let shared = Store()

  /// The machine the panes show. Nil shows all of them.
  var scope: Server.ID?
  /// The project the Projects pane shows.
  var project: String?
  var query = ""
  /// The setting a search result asked for, so its pane can bring it into view.
  var found: String?
  var failure: String?
  var keyQuery = ""
  /// The shortcut being changed, while its sheet is up.
  var keyDraft: KeyDraft?
  /// What a server says about itself beyond its settings.
  private(set) var configs: [Server.ID: JSON] = [:]

  private struct Change {
    let id = UUID()
    let server: Server.ID
    let patch: (JSON) -> JSON
  }
  private var pending: [Change] = []
  /// A server's answer, shown until its own copy moves on from what it was.
  private var answers: [Server.ID: (over: JSON, settings: JSON)] = [:]
  /// One write at a time for each server, so a project's entry is built from the last one.
  @ObservationIgnored private var queues: [Server.ID: Task<Void, Never>] = [:]

  /// The settings of a server, with the changes on their way to it.
  func settings(of server: Server) -> JSON {
    var settings = server.settings
    if let answer = answers[server.id], answer.over == settings { settings = answer.settings }
    for change in pending where change.server == server.id { settings = Rules.applying(change.patch(settings), to: settings) }
    return settings
  }

  func locked(_ path: String, on server: Server) -> String? {
    guard let policy = configs[server.id]?["managedPolicy"],
      Rules.isLocked(path, by: (policy["lockedSettings"]?.array ?? []).compactMap(\.string))
    else { return nil }
    return policy["organization"]?.string ?? "your organization"
  }

  func supports(_ capability: String, _ server: Server) -> Bool {
    configs[server.id]?["environment"]?["capabilities"]?[capability]?.bool == true
  }

  // MARK: Saving

  /// Makes a change on each of these servers. It shows at once and goes back if a server refuses.
  @discardableResult func save(to servers: [Server], _ patch: @escaping (Server, JSON) -> JSON) -> Task<Void, Never> {
    let online = servers.filter { $0.status == .online }
    failure = online.isEmpty ? "Connect a machine to save this setting." : nil
    let writes = online.map { server in
      let change = Change(server: server.id) { patch(server, $0) }
      pending.append(change)
      let before = queues[server.id]
      let write = Task { () -> String? in
        await before?.value
        return await send(change, to: server)
      }
      queues[server.id] = Task { _ = await write.value }
      return (server, write)
    }
    return Task {
      var failed: [(name: String, reason: String)] = []
      var saved: [String] = []
      for (server, write) in writes {
        if let reason = await write.value { failed.append((server.name, reason)) } else { saved.append(server.name) }
      }
      if let message = Rules.failure(failed: failed, saved: saved) { failure = message }
    }
  }

  /// The reason it was not saved, or nil.
  private func send(_ change: Change, to server: Server) async -> String? {
    defer { pending.removeAll { $0.id == change.id } }
    let answer = answers[server.id]
    let current = answer?.over == server.settings ? answer!.settings : server.settings
    let patch = change.patch(current)
    do {
      guard let connection = server.connection else { throw NotConnected(name: server.name) }
      let settings = try await connection.call("server.updateSettings", ["patch": patch], limit: .seconds(60))
      guard settings.object != nil else { return nil }
      answers[server.id] = (server.settings, settings)
      return Rules.dropped(patch, by: settings) ? "This machine does not support the setting. Update T3 Code on it." : nil
    } catch {
      return Failures.describe(error)
    }
  }

  /// A call that changes something other than settings, with its failure shown in the pane.
  func call(_ server: Server, _ method: String, _ payload: JSON = [:]) async -> JSON? {
    failure = nil
    do {
      guard server.status == .online, let connection = server.connection else { throw NotConnected(name: server.name) }
      return try await connection.call(method, payload, limit: .seconds(120))
    } catch {
      failure = Failures.describe(error)
      return nil
    }
  }

  // MARK: Reading

  /// Keeps what a server says about itself up to date while a pane shows it.
  func follow(_ server: Server) async {
    guard let connection = server.connection else { return }
    try? await connection.stream("subscribeServerConfig", [:]) { events in
      for event in events {
        if let config = event["config"] {
          configs[server.id] = config
        } else if let payload = event["payload"]?.object {
          var config = configs[server.id]?.object ?? [:]
          for key in ["keybindings", "managedPolicy"] { if let value = payload[key] { config[key] = value } }
          configs[server.id] = .object(config)
        }
      }
    }
  }

  func keep(config: JSON, of server: Server) { configs[server.id] = config }

  func keep(keybindings: JSON, of server: Server) {
    var config = configs[server.id]?.object ?? [:]
    config["keybindings"] = keybindings
    configs[server.id] = .object(config)
  }
}

struct NotConnected: LocalizedError {
  let name: String
  var errorDescription: String? { "Not connected to \(name) right now. Nothing was sent." }
}

enum Failures {
  static func describe(_ error: Error) -> String {
    headline((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
  }

  /// A refused value comes with the place in the request where it was, which means nothing to a reader.
  static func headline(_ message: String) -> String {
    String(message.prefix { !$0.isNewline })
  }

  /// The first value of a call that keeps answering.
  static func first(_ method: String, over connection: Connection) async throws -> JSON {
    struct Done: Error { let value: JSON }
    do {
      try await connection.stream(method, [:]) { values in
        if let value = values.first { throw Done(value: value) }
      }
    } catch let done as Done {
      return done.value
    }
    return .null
  }
}
