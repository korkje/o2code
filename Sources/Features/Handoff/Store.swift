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

  /// Why a machine's policy turns links off, for those where it does.
  private(set) var linksOff: [Server.ID: String] = [:]
  /// Each machine's links, for Settings.
  private(set) var lists: [Server.ID: LinkList] = [:]
  /// What a forgotten link left to do by hand, by the machine it was on.
  var notices: [Server.ID: String] = [:]
  private(set) var forgettingNow: Set<Forget> = []
  /// The question about to be asked, and the open link sheet.
  var forgetting: Forget?
  var linkForm: LinkForm?

  enum LinkList: Equatable {
    case loading
    case loaded([PeerLink])
    case failed(String)

    var links: [PeerLink] { if case .loaded(let links) = self { links } else { [] } }
  }

  struct Forget: Hashable {
    var server: Server.ID
    var environmentId: String
    var label: String
  }

  func offersLinks(_ server: Server) -> Bool { server.capabilities["peerLinks"]?.bool == true && linksOff[server.id] == nil }

  /// The thread that "Continue on Another Machine" acts on, when it can start now.
  func movable(_ model: AppModel, _ ref: Ref? = nil) -> Ref? {
    guard let thread = ref.map(model.thread) ?? model.selectedThread, let server = model.server(thread.serverId), server.status == .online,
      offersLinks(server), !thread.isArchived, jobs[thread.ref] == nil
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
        try await self.link(
          server, to: model.server(link.server), access: LinkAccess(link.access), label: move.label, environmentId: move.environmentId)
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

  /// The policy is not part of what the app already keeps about a machine, so it is asked for.
  func readPolicy(_ server: Server) async {
    guard server.status == .online, let config = try? await call(server, "server.getConfig", [:]) else { return }
    apply(policy: config["managedPolicy"], to: server.id)
  }

  func apply(policy: JSON?, to server: Server.ID) { linksOff[server] = LinkPolicy.denial(policy) }

  /// Listing asks every linked machine whether it answers, so it can take a moment.
  func readLinks(_ server: Server) async {
    // What is shown stays while it is read again.
    if lists[server.id]?.links.isEmpty != false { lists[server.id] = .loading }
    do {
      let reply = try await call(server, "peerLinks.list", [:])
      lists[server.id] = .loaded((reply["links"]?.array ?? []).compactMap(PeerLink.init))
    } catch is CancellationError {
    } catch {
      lists[server.id] = .failed(error.localizedDescription)
    }
  }

  func forget(_ forget: Forget, in model: AppModel) async {
    guard !forgettingNow.contains(forget), let server = model.server(forget.server) else { return }
    forgettingNow.insert(forget)
    defer { forgettingNow.remove(forget) }
    notices[server.id] = nil
    do {
      let reply = try await call(server, "peerLinks.unlink", ["environmentId": .string(forget.environmentId)])
      if reply["removed"]?.bool == true, reply["endedThere"]?.bool != true {
        notices[server.id] =
          "\(forget.label) did not answer. Revoke “T3\u{a0}Code\u{a0}·\u{a0}…” in \(forget.label)’s Sharing & access to end the session there too."
      }
      await readLinks(server)
    } catch {
      model.problem = "Could not forget the link. \(error.localizedDescription)"
    }
  }

  /// What the link sheet's button does. It stays open, with the reason, when it does not go through.
  func makeLink(_ form: LinkForm, in model: AppModel) async {
    guard !form.isLinking, let server = model.server(form.server), let other = model.server(form.target),
      let id = other.environmentId
    else { return }
    form.isLinking = true
    form.problem = nil
    defer { form.isLinking = false }
    do {
      let known = lists[server.id]?.links.first { $0.environmentId == id }?.urls ?? []
      try await link(server, to: other, access: form.access, label: other.name, environmentId: id, known: known, only: form.address)
      notices[server.id] = nil
      if linkForm === form { linkForm = nil }
      await readLinks(server)
    } catch {
      form.problem = error.localizedDescription
    }
  }

  /// Links a server to another machine with a code this app creates there, as T3's card does. `known`
  /// are addresses a link to it already has. `only` is for a test run, whose servers are all on this Mac.
  private func link(
    _ server: Server, to other: Server?, access: LinkAccess, label: String, environmentId: String, known: [String] = [], only: String? = nil
  ) async throws {
    guard let other else { throw Failed("Not connected to \(label) right now.") }
    let urls = try await addresses(of: other, for: server, label: label, known: known, only: only)
    let first = urls[0]
    var payload: [String: JSON] = [
      "url": .string(first), "pairingCode": .string(try await pairingCode(on: other, access: access)), "access": .string(access.value),
    ]
    // Naming the machine makes the server refuse loopback, which `only` is.
    if only == nil {
      payload["expectedEnvironmentId"] = .string(environmentId)
      payload["expectedLabel"] = .string(label)
      if urls.count > 1 { payload["alternateUrls"] = .array(urls.dropFirst().map(JSON.string)) }
    }
    _ = try await call(server, "peerLinks.link", .object(payload))
  }

  /// Where a server can reach another machine, the best one first. Never empty.
  private func addresses(of other: Server, for server: Server, label: String, known: [String], only: String? = nil) async throws -> [String] {
    if let only { return [only] }
    let config = try await call(other, "server.getConfig", [:])
    let urls = Addresses.links(
      reported: (config["directEndpoints"]?.array ?? []).compactMap { $0["httpBaseUrl"]?.string } + known,
      paired: other.session.server.base)
    guard !urls.isEmpty else {
      throw Failed("\(server.name) has no address to reach \(label) at. A link needs an https or Tailscale address.")
    }
    return urls
  }

  /// Gives an agent the link it asked for. Whether that worked; the form says why not.
  func answer(_ request: LinkRequest, with form: LinkForm, useExisting: Bool, in model: AppModel) async -> Bool {
    guard !form.isLinking, let server = model.server(form.server) else { return false }
    form.isLinking = true
    form.problem = nil
    defer { form.isLinking = false }
    do {
      var answer: [String: JSON] = ["type": "link", "access": .string(form.access.value)]
      if let url = request.url {
        answer["urls"] = [.string(url)]
        answer["pairingCode"] = .string(form.code.trimmingCharacters(in: .whitespacesAndNewlines))
      } else {
        guard let other = model.server(form.target), let id = other.environmentId else { return false }
        if useExisting {
          answer = ["type": "use-existing", "environmentId": .string(id)]
        } else {
          answer["urls"] = .array(try await addresses(of: other, for: server, label: other.name, known: [], only: form.address).map(JSON.string))
          answer["environmentId"] = .string(id)
          answer["label"] = .string(other.name)
          answer["pairingCode"] = .string(try await pairingCode(on: other, access: form.access))
        }
      }
      _ = try await call(server, "peerLinks.answerRequest", request.answer(.object(answer)))
      return true
    } catch {
      form.problem = error.localizedDescription
      return false
    }
  }

  func decline(_ request: LinkRequest, on server: Server) async throws {
    _ = try await call(server, "peerLinks.answerRequest", request.answer(["type": "decline"]))
  }

  private func pairingCode(on server: Server, access: LinkAccess) async throws -> String {
    guard server.capabilities["peerLinkPairingCodes"]?.bool == true else {
      throw Failed("Update T3 Code on \(server.name) to link it from here.")
    }
    var request = URLRequest(url: server.session.server.base.appending(path: "api/auth/pairing-token"), timeoutInterval: 8)
    request.httpMethod = "POST"
    request.setValue("Bearer \(server.session.token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let body: JSON = ["label": "T3 Code link", "access": .string(access.value), "purpose": "peer-link"]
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
