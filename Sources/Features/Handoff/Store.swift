import Foundation
import O2Core
import T3Kit

/// What each thread's move stands at, and the moves started from here.
@Observable final class HandoffStore {
  static let shared = HandoffStore()

  /// What this app is doing for a move before the server has it.
  enum Job: Equatable {
    case linking(String)
    /// The clone's project, to cancel it by.
    case adding(String, percent: Int?, projectId: String, server: Server.ID)
    case starting(String)
  }

  private(set) var jobs: [Ref: Job] = [:]
  /// Why the last answer to an agent's card did not go through.
  private(set) var problems: [Ref: String] = [:]
  /// Failed moves closed here, hidden until the server clears them.
  private(set) var dismissed: Set<String> = []
  /// The open sheet, and the agent's card last shown.
  var sheet: MoveForm?
  @ObservationIgnored var card: MoveForm?

  static func offersLinks(_ server: Server) -> Bool { server.capabilities["peerLinks"]?.bool == true }

  /// The thread that "Continue on Another Machine" acts on, when it can start now.
  func movable(_ model: AppModel) -> Ref? {
    guard let thread = model.selectedThread, let server = model.server(thread.serverId), server.status == .online,
      Self.offersLinks(server), !thread.isArchived, jobs[thread.ref] == nil
    else { return nil }
    return Rules.canStart(thread.departure) && Rules.refusal(thread.id, thread.moveFacts) == nil ? thread.ref : nil
  }

  func ask(_ thread: Ref) { sheet = MoveForm(thread: thread) }

  // MARK: Following a moved thread

  /// The app's connection to the machine a thread went to.
  func destination(_ departure: Departure, in model: AppModel) -> Server? {
    model.servers.first { $0.environmentId == departure.environmentId }
  }

  /// Goes to where a moved thread continues. What was written and not sent goes along.
  func open(_ departure: Departure, from thread: Ref, in model: AppModel) async {
    guard departure.state == .departed, let id = departure.threadId, let server = destination(departure, in: model) else { return }
    // Its own list of threads may be a moment behind.
    for _ in 0..<50 where server.shell.threads[id] == nil { try? await Task.sleep(for: .milliseconds(100)) }
    guard server.shell.threads[id] != nil else {
      model.problem = "The thread has moved to \(server.name), but it can’t be read there yet."
      return
    }
    let there = Ref(server: server.id, id: id)
    let draft = model.sideDraft(thread)
    if !draft.isEmpty, model.sideDraft(there).isEmpty {
      model.setSideDraft(there) { $0 = draft }
      model.setSideDraft(thread) { ($0.text, $0.contexts) = ("", []) }
    }
    model.destination = .thread(there)
  }

  // MARK: Moving

  struct Move {
    var thread: Ref
    var environmentId: String
    var label: String
    var projectId: String?
    /// The agent's request this answers.
    var requestId: String?
    /// The machine to link first, and what agents may do there.
    var link: (server: Server.ID, access: RuntimeMode)?
    /// The repository to clone there first.
    var clone: (server: Server.ID, remote: String, path: String, subdirectory: String, title: String)?
  }

  private struct Failed: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
  }

  func start(_ move: Move, in model: AppModel) async {
    let ref = move.thread
    guard jobs[ref] == nil, let server = model.server(ref.server) else { return }
    problems[ref] = nil
    jobs[ref] = .starting(move.label)
    defer { jobs[ref] = nil }
    do {
      var move = move
      if let link = move.link {
        jobs[ref] = .linking(move.label)
        try await self.link(server, to: model.server(link.server), access: link.access, label: move.label, environmentId: move.environmentId)
      }
      if let clone = move.clone { move.projectId = try await self.clone(clone, on: model.server(clone.server), for: ref, label: move.label) }
      jobs[ref] = .starting(move.label)
      var payload: [String: JSON] = ["threadId": .string(ref.id), "environmentId": .string(move.environmentId)]
      payload["projectId"] = move.projectId.map(JSON.string)
      payload["turnItemId"] = move.requestId.map(JSON.string)
      let moved = Departure(try await call(server, "threadHandoff.start", .object(payload)))
      // Whoever moved it makes it theirs where it landed, when this app is connected there.
      if let moved, moved.state == .departed, let threadId = moved.threadId,
        let there = model.servers.first(where: { $0.environmentId == moved.environmentId })
      {
        _ = try? await call(there, "threadHandoff.adopt", ["threadId": .string(threadId)])
      }
    } catch is CancellationError {
      return
    } catch ConnectionError.closed {
      // The server owns a move once it has it, and the thread shows how it went.
      return
    } catch {
      // A move that got under way records its failure, and the thread says it.
      try? await Task.sleep(for: .milliseconds(300))
      guard model.thread(ref)?.departure?.state != .failed else { return }
      if move.requestId == nil {
        model.problem = "Could not move the thread to \(move.label). \(error.localizedDescription)"
      } else {
        problems[ref] = error.localizedDescription
      }
    }
  }

  /// Keeps the thread here: cancels a move that waits for its turn to end.
  func keep(_ thread: Ref, in model: AppModel) async {
    await act("Could not cancel the move", on: thread, "threadHandoff.cancel", ["threadId": .string(thread.id)], in: model)
  }

  func dismiss(_ thread: Ref, _ handoffId: String, in model: AppModel) async {
    // Hidden here at once. Clearing it on the server closes it for every app.
    dismissed.insert(handoffId)
    _ = try? await call(model.server(thread.server), "threadHandoff.cancel", ["threadId": .string(thread.id), "handoffId": .string(handoffId)])
  }

  func decline(_ thread: Ref, _ requestId: String, in model: AppModel) async {
    problems[thread] = nil
    do {
      _ = try await call(model.server(thread.server), "threadHandoff.cancel", ["threadId": .string(thread.id), "turnItemId": .string(requestId)])
    } catch {
      problems[thread] = error.localizedDescription
    }
  }

  func adopt(_ thread: Ref, in model: AppModel) async {
    await act("Could not make it a normal thread", on: thread, "threadHandoff.adopt", ["threadId": .string(thread.id)], in: model)
  }

  func cancelAdding(_ thread: Ref, in model: AppModel) async {
    guard case .adding(_, _, let projectId, let server) = jobs[thread] else { return }
    _ = try? await call(model.server(server), "projectClone.cancel", ["projectId": .string(projectId)])
  }

  private func act(_ failure: String, on thread: Ref, _ method: String, _ payload: JSON, in model: AppModel) async {
    do {
      _ = try await call(model.server(thread.server), method, payload)
    } catch {
      model.problem = "\(failure). \(error.localizedDescription)"
    }
  }

  private func call(_ server: Server?, _ method: String, _ payload: JSON) async throws -> JSON {
    guard let server, let connection = server.connection, server.status == .online else {
      throw Failed("Not connected to \(server?.name ?? "that machine") right now.")
    }
    return try await connection.call(method, payload)
  }

  // MARK: Linking

  /// Links the thread's server to another machine with a code this app creates there, as T3's card does.
  private func link(_ server: Server, to other: Server?, access: RuntimeMode, label: String, environmentId: String) async throws {
    guard let other else { throw Failed("Not connected to \(label) right now.") }
    let config = try await call(other, "server.getConfig", [:])
    let urls = Addresses.links(
      reported: (config["directEndpoints"]?.array ?? []).compactMap { $0["httpBaseUrl"]?.string },
      paired: other.session.server.base)
    guard let first = urls.first else {
      throw Failed("\(server.name) has no address to reach \(label) at. A link needs an https or Tailscale address.")
    }
    var payload: [String: JSON] = [
      "url": .string(first), "pairingCode": .string(try await pairingCode(on: other, access: access)), "access": .string(access.rawValue),
      "expectedEnvironmentId": .string(environmentId), "expectedLabel": .string(label),
    ]
    if urls.count > 1 { payload["alternateUrls"] = .array(urls.dropFirst().map(JSON.string)) }
    _ = try await call(server, "peerLinks.link", .object(payload))
  }

  private func pairingCode(on server: Server, access: RuntimeMode) async throws -> String {
    guard server.capabilities["peerLinkPairingCodes"]?.bool == true else {
      throw Failed("Update T3 Code on \(server.name) to link it from here.")
    }
    var request = URLRequest(url: server.session.server.base.appending(path: "api/auth/pairing-token"), timeoutInterval: 8)
    request.httpMethod = "POST"
    request.setValue("Bearer \(server.session.token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let body: JSON = ["label": "T3 Code link", "access": .string(access.rawValue), "purpose": "peer-link"]
    request.httpBody = Data(body.serialized().utf8)
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    if status == 401 || status == 403 { throw Failed("Your session on \(server.name) cannot create pairing codes. Link them in T3 Code instead.") }
    guard status == 200, let code = (try? JSON.parse(data))?["credential"]?.string else {
      throw Failed("Could not get a pairing code from \(server.name).")
    }
    return code
  }

  // MARK: Cloning

  private struct Cloned: Error { let projectId: String }

  private func clone(
    _ clone: (server: Server.ID, remote: String, path: String, subdirectory: String, title: String), on server: Server?, for thread: Ref,
    label: String
  ) async throws -> String {
    var projectId = UUID().uuidString.lowercased()
    var payload: [String: JSON] = [
      "projectId": .string(projectId), "title": .string(clone.title), "createdAt": .date(.now),
      "remoteUrl": .string(clone.remote), "destinationPath": .string(clone.path),
    ]
    if !clone.subdirectory.isEmpty { payload["subdirectory"] = .string(clone.subdirectory) }
    // A clone listed from before is not this one.
    let started = Date.now.addingTimeInterval(-30)
    let reply = try await call(server, "projectClone.start", .object(payload))
    // The server reuses a project that already owns the empty folder.
    projectId = reply["projectId"]?.string ?? projectId
    jobs[thread] = .adding(label, percent: nil, projectId: projectId, server: clone.server)
    guard let server, let connection = server.connection else { throw Failed("Not connected to \(label) right now.") }
    do {
      var seen = false
      try await connection.stream("subscribeProjectClones", [:]) { events in
        for list in events {
          let entry = list.array?.first { $0["projectId"]?.string == projectId && ($0["startedAt"]?.date ?? .now) >= started }
          guard let entry else {
            // Gone after it was seen means removed.
            if seen { throw CancellationError() }
            continue
          }
          seen = true
          switch entry["phase"]?.string {
          case "done": throw Cloned(projectId: projectId)
          case "failed": throw Failed(entry["error"]?.string ?? "Could not clone the project there.")
          case "cancelled": throw CancellationError()
          default: self.jobs[thread] = .adding(label, percent: entry["percent"]?.int, projectId: projectId, server: clone.server)
          }
        }
      }
    } catch let done as Cloned {
      return done.projectId
    }
    throw Failed("Could not clone the project there.")
  }
}
