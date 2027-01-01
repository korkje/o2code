import Foundation

/// Everything the app asks the server to change.
public enum Command: Sendable {
  public enum Delivery: Sendable {
    /// Starts a turn, or joins the running one the way the server prefers.
    case auto
    /// Waits until the running turn is done.
    case queue
  }

  case send(threadId: String, text: String, delivery: Delivery)
  /// Has the agent carry out a plan it proposed.
  case implement(threadId: String, planId: String, plan: String)
  /// Goes on with a turn that was cut short.
  case resume(threadId: String, runId: String)
  /// A new thread with everything up to and including a turn. A side chat stays with its parent and
  /// out of the thread list.
  case fork(threadId: String, runId: String?, into: String, title: String?, isSideChat: Bool)
  /// Takes the conversation back, and the files too if asked.
  case rewind(threadId: String, ThreadDetail.Checkpoint, restoringFiles: Bool)
  case stop(threadId: String)
  /// Brings what a fork came to back into the thread it was made from.
  case mergeBack(threadId: String, into: String, runId: String)
  /// Lets go of the agent's process. The next message starts it again.
  case disconnect(threadId: String, sessionId: String)
  /// Takes back a waiting message, or gives it to the running turn at once.
  case unqueue(threadId: String, runId: String), sendQueuedNow(threadId: String, runId: String, activeRunId: String)
  case decide(threadId: String, requestId: String, decision: String)
  case answer(threadId: String, requestId: String, answers: [String: JSON])
  /// Puts a question aside without an answer.
  case dismiss(threadId: String, requestId: String)
  case setModel(threadId: String, ModelChoice)
  case setMode(threadId: String, RuntimeMode)
  case setPlanning(threadId: String, Bool)
  case rename(threadId: String, String)
  /// Joins a group, or leaves it. Refused when the thread is no longer in `from`.
  case setGroup(threadId: String, ThreadGroup?, from: ThreadGroup?)
  /// Lets the server write the title again.
  case regenerateTitle(threadId: String)
  /// `restoring` is the thread's `unsettledAt` from before it was settled, to undo that without
  /// moving the thread to the top.
  case settle(threadId: String), unsettle(threadId: String, restoring: JSON? = nil)
  /// `key` is the place among the pinned threads.
  case pin(threadId: String, key: String? = nil), unpin(threadId: String)
  case reorderPinned(threadId: String, key: String), reorderActive(threadId: String, key: String)
  case snooze(threadId: String, until: Date), unsnooze(threadId: String)
  case archive(threadId: String), unarchive(threadId: String), delete(threadId: String)
  case visit(threadId: String), markUnread(threadId: String)

  /// The request for the server, with ids of its own. To try again after a lost answer, send the
  /// same request: the server recognises the id and does the work once.
  public func request() -> Request {
    var fields: [String: JSON]
    func command(_ type: String, _ threadId: String, _ more: [String: JSON] = [:]) -> [String: JSON] {
      more.merging(["type": .string(type), "threadId": .string(threadId)]) { $1 }
    }
    switch self {
    case .send(let id, let text, let delivery):
      fields = command("message.dispatch", id, [
        "createdBy": "user", "creationSource": "web", "messageId": Self.newId(), "text": .string(text), "attachments": [],
      ])
      switch delivery {
      case .auto:
        fields["deliveryIntent"] = "auto"
        fields["dispatchMode"] = ["type": "start_immediately"]
      case .queue: fields["dispatchMode"] = ["type": "queue_after_active"]
      }
    case .implement(let id, let planId, let plan):
      fields = Self.message(id, Self.implementing(plan))
      fields["sourcePlanRef"] = ["threadId": .string(id), "planId": .string(planId)]
    case .resume(let id, let run):
      fields = Self.message(id, "Continue where you left off.")
      fields["manualContinuationOfRunId"] = .string(run)
    case .fork(let id, let run, let target, let title, let isSideChat):
      fields = [
        "type": "thread.fork", "createdBy": "user", "creationSource": "web", "sourceThreadId": .string(id), "targetThreadId": .string(target),
        "sourcePoint": run.map { ["type": "run", "runId": .string($0)] } ?? ["type": "latest_stable"],
      ]
      fields["title"] = title.map(JSON.string)
      if isSideChat { fields["sideChat"] = true }
    case .rewind(let id, let checkpoint, let restoringFiles):
      fields = command("checkpoint.rollback", id, [
        "scopeId": .string(checkpoint.scopeId), "checkpointId": .string(checkpoint.id), "restoreFiles": .bool(restoringFiles),
      ])
    case .mergeBack(let id, let target, let run):
      fields = [
        "type": "thread.merge_back", "createdBy": "user", "creationSource": "web", "sourceThreadId": .string(id),
        "targetThreadId": .string(target), "sourcePoint": ["type": "run", "runId": .string(run)],
      ]
    case .disconnect(let id, let session):
      fields = command("provider-session.detach", id, ["providerSessionId": .string(session), "reason": "client-requested"])
    case .stop(let id): fields = command("thread.stop", id)
    case .unqueue(let id, let run): fields = command("queued-run.cancel", id, ["runId": .string(run)])
    case .sendQueuedNow(let id, let run, let active):
      fields = command("queued-message.promote-to-steer", id, ["queuedRunId": .string(run), "targetRunId": .string(active)])
    case .decide(let id, let request, let decision):
      fields = command("runtime-request.respond", id, ["requestId": .string(request), "decision": .string(decision)])
    case .answer(let id, let request, let answers):
      fields = command("runtime-request.respond", id, ["requestId": .string(request), "answers": .object(answers)])
    case .dismiss(let id, let request): fields = command("thread.user-input.dismiss", id, ["requestId": .string(request)])
    case .setModel(let id, let choice): fields = command("thread.model-selection.set", id, ["modelSelection": choice.json])
    case .setMode(let id, let mode): fields = command("thread.runtime-mode.set", id, ["runtimeMode": .string(mode.rawValue)])
    case .setPlanning(let id, let on): fields = command("thread.interaction-mode.set", id, ["interactionMode": on ? "plan" : "default"])
    case .rename(let id, let title): fields = command("thread.metadata.update", id, ["title": .string(title)])
    case .setGroup(let id, let group, let old): fields = command("thread.group.set", id, ["group": group?.json ?? .null, "expectedGroup": old?.json ?? .null])
    case .regenerateTitle(let id): fields = command("thread.metadata.update", id, ["regenerateTitle": true])
    case .settle(let id): fields = command("thread.settle", id)
    case .unsettle(let id, let restoring):
      fields = command("thread.unsettle", id, ["reason": "user"])
      fields["restoreUnsettledAt"] = restoring
    case .pin(let id, let key): fields = command("thread.pin", id, key.map { ["orderKey": .string($0)] } ?? [:])
    case .reorderPinned(let id, let key): fields = command("thread.pin.reorder", id, ["orderKey": .string(key)])
    case .reorderActive(let id, let key): fields = command("thread.active.reorder", id, ["orderKey": .string(key)])
    case .snooze(let id, let date): fields = command("thread.snooze", id, ["snoozedUntil": .date(date)])
    case .unsnooze(let id): fields = command("thread.unsnooze", id, ["reason": "user"])
    case .unpin(let id): fields = command("thread.unpin", id)
    case .archive(let id): fields = command("thread.archive", id)
    case .delete(let id): fields = command("thread.delete", id)
    case .unarchive(let id): fields = command("thread.unarchive", id)
    case .visit(let id): fields = command("thread.visit", id, ["visitedAt": .date(.now)])
    case .markUnread(let id): fields = command("thread.mark-unread", id)
    }
    fields["commandId"] = Self.newId()
    return Request(method: "orchestration.dispatchCommand", payload: .object(fields))
  }

  public static func implementing(_ plan: String) -> String { "PLEASE IMPLEMENT THIS PLAN:\n" + plan }

  private static func message(_ threadId: String, _ text: String) -> [String: JSON] {
    [
      "type": "message.dispatch", "threadId": .string(threadId), "createdBy": "user", "creationSource": "web", "messageId": newId(),
      "text": .string(text), "attachments": [], "deliveryIntent": "auto", "dispatchMode": ["type": "start_immediately"],
    ]
  }

  /// Creates a thread with its first message; the answer holds `threadId`. The server writes the title.
  public static func launch(
    projectId: String, text: String, model: ModelChoice, mode: RuntimeMode, isPlanning: Bool, inNewWorktree: Bool, group: ThreadGroup? = nil
  ) -> Request {
    let firstLine = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first
    var fields: [String: JSON] = [
        "commandId": newId(), "creationSource": "web", "projectId": .string(projectId),
        "title": .string(firstLine.map { String($0.prefix(80)) } ?? "New thread"), "generateTitle": true,
        "modelSelection": model.json, "runtimeMode": .string(mode.rawValue), "interactionMode": isPlanning ? "plan" : "default",
        "workspaceStrategy": ["type": inNewWorktree ? "worktree" : "root"],
        "initialMessage": ["text": .string(text), "attachments": []],
      ]
    fields["group"] = group?.json
    return Request(method: "orchestration.launchThread", payload: .object(fields))
  }

  /// Adds an existing folder on the server's machine as a project.
  public static func addProject(title: String, path: String) -> Request {
    Request(
      method: "projects.mutate",
      payload: [
        "type": "project.create", "commandId": newId(), "projectId": newId(), "title": .string(title),
        "workspaceRoot": .string(path), "createdAt": .date(.now),
      ])
  }

  public struct Request: Sendable {
    public var method: String
    public var payload: JSON
  }

  static func newId() -> JSON { .string(UUID().uuidString.lowercased()) }
}

extension Connection {
  /// Sends a change and waits up to a minute for the server to confirm it.
  @discardableResult public func run(_ request: Command.Request) async throws -> JSON {
    try await call(request.method, request.payload, limit: .seconds(60))
  }

  /// The image T3 shows for a project without a chosen icon. Nil when the project has none.
  public func image(of project: Project) async throws -> Data? {
    var resource: [String: JSON] = ["_tag": "project-favicon", "cwd": .string(project.path)]
    resource["path"] = project.imagePath.map(JSON.string)
    return try await asset(.object(resource))
  }

  /// A file the server keeps or can reach, named as T3's `AssetResource`. Nil when there is none.
  public func asset(_ resource: JSON) async throws -> Data? {
    let reply = try await call("assets.createUrl", ["resource": resource])
    guard let path = reply["relativeUrl"]?.string, path.hasPrefix("/api/assets/"), let url = URL(string: path, relativeTo: session.server.base),
      url.lastPathComponent != "project-favicon-missing"
    else { return nil }
    let (data, response) = try await URLSession.shared.data(from: url)
    return (response as? HTTPURLResponse)?.statusCode == 200 ? data : nil
  }

  /// Which of the server's sign-ins this Mac is. The socket has no call for it.
  public func sessionId() async -> String? {
    var request = URLRequest(url: session.server.base.appending(path: "api/auth/session"))
    request.setValue("Bearer \(session.token)", forHTTPHeaderField: "Authorization")
    guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
    return (try? JSON.parse(data))?["sessionId"]?.string
  }

  /// One page of a thread's entries from before `cursor`.
  public func history(threadId: String, before cursor: String) async throws -> HistoryPage {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove("/")
    let id = threadId.addingPercentEncoding(withAllowedCharacters: allowed) ?? threadId
    var parts = URLComponents(url: session.server.base, resolvingAgainstBaseURL: false)!
    parts.percentEncodedPath = "/api/orchestration/threads/\(id)/history"
    parts.queryItems = [URLQueryItem(name: "cursor", value: cursor)]
    var request = URLRequest(url: parts.url!)
    request.setValue("Bearer \(session.token)", forHTTPHeaderField: "Authorization")
    request.setValue("2", forHTTPHeaderField: "x-t3-orchestration-protocol")
    let (data, response) = try await URLSession.shared.data(for: request)
    let reply = try JSON.parse(data)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ConnectionError.rejected(reply) }
    return HistoryPage(reply)
  }
}
