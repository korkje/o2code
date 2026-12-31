import Foundation

/// Where a thread's move stands, as its record keeps it (`OrchestrationV2ThreadHandoff`).
public struct Departure: Hashable, Sendable {
  public enum State: String, Sendable { case pending, departing, departed, failed }
  public var state: State
  public var handoffId: String
  public var environmentId: String
  /// The name of the machine it goes to.
  public var label: String
  /// The thread it continues as there.
  public var threadId: String?
  public var lastError: String?

  /// The copy left behind takes no messages once the move is under way.
  public var closesComposer: Bool { state == .departing || state == .departed }

  /// Nil without a move, and for a state a newer server has.
  public init?(_ json: JSON?) {
    guard let json, let state = json["state"]?.string.flatMap(State.init) else { return nil }
    self.state = state
    handoffId = json["handoffId"]?.string ?? ""
    environmentId = json["environmentId"]?.string ?? ""
    label = json["label"]?.string ?? "another machine"
    threadId = json["threadId"]?.string
    lastError = json["lastError"]?.string
  }
}

/// What decides whether a thread can move to another machine.
public struct MoveFacts: Hashable, Sendable {
  public var departure: Departure?
  /// Set on a thread that arrived over a link: the link's access, its name and whether it was taken over.
  public var linkAccess: String?
  public var linkLabel = ""
  public var isAdopted = false
  public var isArchived = false
  public var isRunning = false
  /// The server holds something that a move would cut off.
  public var isBlocked = false
  public var hasSubagentWork = false

  public init() {}

  public init(_ json: JSON, archived: Bool = false) {
    departure = Departure(json["handoff"])
    linkAccess = json["linkOrigin"]?["access"]?.string
    linkLabel = json["linkOrigin"]?["label"]?.string ?? ""
    isAdopted = json["linkOrigin"]?["adopted"]?.bool == true
    isArchived = archived || json["archivedAt"]?.string != nil
    isBlocked = json["handoffBlocked"]?.bool == true
    let tasks = (json["pendingBackgroundTasks"]?.array ?? []).compactMap { $0["kind"]?.string }
    hasSubagentWork = tasks.contains("subagent")
    let raw = json["status"]?.string ?? "idle"
    // As in T3, a thread parked on background work counts as idle.
    let isParked = raw != "failed" && tasks.contains { ["subagent", "monitor", "background_task"].contains($0) }
    let run = json["activityRunStatus"]?.string ?? raw
    isRunning = !isParked && ["preparing", "queued", "starting", "running", "waiting"].contains(run)
  }
}
