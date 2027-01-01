import Foundation

/// Another thread that an entry speaks of.
public struct Related: Equatable, Sendable {
  public var threadId: String
  /// Nil when it is on the same machine.
  public var environmentId: String?
  public var title: String?

  public init(threadId: String, environmentId: String? = nil, title: String? = nil) {
    (self.threadId, self.environmentId, self.title) = (threadId, environmentId, title)
  }

  init?(_ json: JSON?) {
    guard let id = json?["threadId"]?.string else { return nil }
    self.init(threadId: id, environmentId: json?["environmentId"]?.string, title: json?["title"]?.string)
  }
}

extension Entry {
  /// How a message came to the agent, when that is worth a word.
  public enum Delivery: Equatable, Sendable {
    /// Given to a turn that was running.
    case steered
    /// The agent reads it between its steps.
    case unread
    case cancelled
    case failed
  }

  /// Something that happened to the thread itself. The names in it are known to the one who draws it.
  public enum Mark: Equatable, Sendable {
    case stopped(reason: String)
    /// Another agent or model went on with the thread.
    case handoff(from: [Endpoint], to: Endpoint)
    /// `source` is where this thread came from, or nil when it can't be told.
    case fork(source: Related?)
    case created(Related)
  }

  public struct Endpoint: Equatable, Sendable {
    public var agentId: String
    public var model: String?

    public init(agentId: String, model: String? = nil) { (self.agentId, self.model) = (agentId, model) }
  }

  public struct ModelSwitch: Equatable, Sendable {
    public var from: ModelChoice
    public var to: ModelChoice
  }

  /// That someone asked to stop a turn.
  public struct StopRequest: Equatable, Sendable {
    /// The thread whose agent asked, when a person did not.
    public var by: Related?
    /// Set when the agent did not confirm it in time.
    public var unresponsiveSince: Date?
  }

  static func delivery(_ json: JSON, status: String) -> Delivery? {
    let isSteer = ["steer", "promoted_queued_to_steer"].contains(json["inputIntent"]?.string ?? "")
    if status == "failed" { return .failed }
    guard isSteer else { return nil }
    return status == "cancelled" ? .cancelled : status == "pending" ? .unread : .steered
  }

  static func mark(_ json: JSON, type: String) -> Mark? {
    switch type {
    case "run_interrupt_result": return .stopped(reason: json["message"]?.string ?? "")
    case "handoff":
      guard let to = json["toProviderInstanceId"]?.string else { return nil }
      let chosen = (json["fromModelSelections"]?.array ?? []).compactMap(ModelChoice.init).map { Endpoint(agentId: $0.agentId, model: $0.model) }
      let from = chosen.isEmpty ? (json["fromProviderInstanceIds"]?.array ?? []).compactMap(\.string).map { Endpoint(agentId: $0) } : chosen
      return .handoff(from: from, to: Endpoint(agentId: to, model: json["toModel"]?.string))
    case "fork":
      let source = json["source"]
      if source?["type"]?.string == "run" { return .fork(source: Related(source)) }
      return .fork(source: nil)
    case "thread_created": return json["targetThreadId"]?.string.map { .created(Related(threadId: $0, title: json["title"]?.string)) }
    default: return nil
    }
  }

  /// What a request to link a machine, or to send a report, came to. Nil while it waits for the person.
  static func outcome(_ json: JSON, type: String, isLocal: Bool) -> String? {
    if type == "feedback_request" {
      switch json["feedbackStatus"]?.string {
      case "sent": return "Report to the T3 team · Sent"
      case "declined": return "Report to the T3 team · Not sent"
      case "cancelled": return "Report to the T3 team · Closed without sending"
      default: return isLocal ? nil : "Report to the T3 team · Waiting in the original thread"
      }
    }
    switch json["linkStatus"]?.string {
    case "linked": return "Linked \(json["linkedLabel"]?.string ?? "another machine")"
    case "declined": return "Link a machine · Declined"
    case "cancelled": return "Link a machine · Closed"
    case "failed": return json["failure"]?.string.map { "Link a machine · \($0)" } ?? "Link a machine · Failed"
    default: return isLocal ? nil : "Link a machine · Waiting in the original thread"
    }
  }

  /// "Running", as T3 calls how a subagent is doing.
  public var stateName: String? {
    switch status {
    case "pending": "Queued"
    case "running": "Running"
    case "waiting": "Waiting"
    case "idle": "Idle"
    case "completed": nil
    case "failed": "Failed"
    case "cancelled", "interrupted": "Stopped"
    default: nil
    }
  }
}
