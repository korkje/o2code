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
  case stop(threadId: String)
  case decide(threadId: String, requestId: String, decision: String)
  case answer(threadId: String, requestId: String, answers: [String: JSON])
  case setModel(threadId: String, ModelChoice)
  case setMode(threadId: String, RuntimeMode)
  case setPlanning(threadId: String, Bool)
  case rename(threadId: String, String)
  case settle(threadId: String), unsettle(threadId: String)
  case pin(threadId: String), unpin(threadId: String)
  case archive(threadId: String), unarchive(threadId: String)
  case visit(threadId: String), markUnread(threadId: String)

  public var json: JSON {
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
    case .stop(let id): fields = command("thread.stop", id)
    case .decide(let id, let request, let decision):
      fields = command("runtime-request.respond", id, ["requestId": .string(request), "decision": .string(decision)])
    case .answer(let id, let request, let answers):
      fields = command("runtime-request.respond", id, ["requestId": .string(request), "answers": .object(answers)])
    case .setModel(let id, let choice): fields = command("thread.model-selection.set", id, ["modelSelection": choice.json])
    case .setMode(let id, let mode): fields = command("thread.runtime-mode.set", id, ["runtimeMode": .string(mode.rawValue)])
    case .setPlanning(let id, let on): fields = command("thread.interaction-mode.set", id, ["interactionMode": on ? "plan" : "default"])
    case .rename(let id, let title): fields = command("thread.metadata.update", id, ["title": .string(title)])
    case .settle(let id): fields = command("thread.settle", id)
    case .unsettle(let id): fields = command("thread.unsettle", id, ["reason": "user"])
    case .pin(let id): fields = command("thread.pin", id)
    case .unpin(let id): fields = command("thread.unpin", id)
    case .archive(let id): fields = command("thread.archive", id)
    case .unarchive(let id): fields = command("thread.unarchive", id)
    case .visit(let id): fields = command("thread.visit", id, ["visitedAt": .date(.now)])
    case .markUnread(let id): fields = command("thread.mark-unread", id)
    }
    fields["commandId"] = Self.newId()
    return .object(fields)
  }

  static func newId() -> JSON { .string(UUID().uuidString.lowercased()) }
}

extension Connection {
  public func run(_ command: Command) async throws {
    _ = try await call("orchestration.dispatchCommand", command.json)
  }

  /// Creates a thread with its first message and returns its id. The server writes the title.
  public func launch(
    projectId: String, text: String, model: ModelChoice, mode: RuntimeMode, isPlanning: Bool, inNewWorktree: Bool
  ) async throws -> String {
    let title = text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(80)) } ?? "New thread"
    let reply = try await call(
      "orchestration.launchThread",
      [
        "commandId": Command.newId(), "creationSource": "web", "projectId": .string(projectId),
        "title": .string(title), "generateTitle": true, "modelSelection": model.json,
        "runtimeMode": .string(mode.rawValue), "interactionMode": isPlanning ? "plan" : "default",
        "workspaceStrategy": ["type": inNewWorktree ? "worktree" : "root"],
        "initialMessage": ["text": .string(text), "attachments": []],
      ])
    guard let id = reply["threadId"]?.string else { throw ConnectionError.rejected(reply) }
    return id
  }

  /// One page of a thread's entries from before `cursor`.
  public func history(threadId: String, before cursor: String) async throws -> JSON {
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
    return reply
  }
}
