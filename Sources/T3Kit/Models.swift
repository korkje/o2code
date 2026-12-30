import Foundation

public struct Project: Identifiable, Hashable, Sendable {
  public let id: String
  public internal(set) var serverId = ""
  public var title: String
  public var path: String
  public var defaultModel: ModelChoice?
  public var isArchived: Bool

  init?(_ json: JSON) {
    guard let id = json["id"]?.string else { return nil }
    self.id = id
    title = json["title"]?.string ?? "Untitled"
    path = json["workspaceRoot"]?.string ?? ""
    defaultModel = json["defaultModelSelection"].flatMap(ModelChoice.init)
    isArchived = json["archivedAt"]?.string != nil
  }
}

/// Which agent, model and options a thread runs with. `options` is passed through untouched.
public struct ModelChoice: Hashable, Sendable {
  public var agentId: String
  public var model: String
  public var options: [String: JSON]

  public init(agentId: String, model: String, options: [String: JSON] = [:]) {
    self.agentId = agentId
    self.model = model
    self.options = options
  }

  init?(_ json: JSON) {
    guard let agent = json["instanceId"]?.string ?? json["provider"]?.string, let model = json["model"]?.string else { return nil }
    agentId = agent
    self.model = model
    if let list = json["options"]?.array {
      options = Dictionary(list.compactMap { item in item["id"]?.string.map { ($0, item["value"] ?? .null) } }, uniquingKeysWith: { $1 })
    } else {
      options = json["options"]?.object ?? [:]
    }
  }

  var json: JSON {
    var fields: [String: JSON] = ["instanceId": .string(agentId), "model": .string(model)]
    if !options.isEmpty {
      fields["options"] = .array(options.sorted { $0.key < $1.key }.map { ["id": .string($0.key), "value": $0.value] })
    }
    return .object(fields)
  }
}

/// An agent the server can run, such as Codex or Claude, with its models.
public struct Agent: Identifiable, Hashable, Sendable {
  public struct Model: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var isDefault: Bool
    public var options: [Option]
  }

  public struct Option: Identifiable, Hashable, Sendable {
    public struct Choice: Identifiable, Hashable, Sendable {
      public let id: String
      public var label: String
      public var isDefault: Bool
    }
    public let id: String
    public var label: String
    /// Empty for an on/off option.
    public var choices: [Choice]
    public var isReasoning: Bool
  }

  public let id: String
  public var driver: String
  public var name: String
  public var isReady: Bool
  public var models: [Model]

  init?(_ json: JSON) {
    guard let id = json["instanceId"]?.string else { return nil }
    self.id = id
    driver = json["driver"]?.string ?? id
    name = json["displayName"]?.string ?? id
    isReady =
      json["enabled"]?.bool == true && json["installed"]?.bool == true
      && !["error", "disabled"].contains(json["status"]?.string ?? "")
    models = (json["models"]?.array ?? []).compactMap { model in
      guard let slug = model["slug"]?.string else { return nil }
      return Model(
        id: slug, name: model["name"]?.string ?? slug, isDefault: model["isDefault"]?.bool ?? false,
        options: (model["capabilities"]?["optionDescriptors"]?.array ?? []).compactMap { option in
          guard let id = option["id"]?.string else { return nil }
          return Option(
            id: id, label: option["label"]?.string ?? id,
            choices: (option["options"]?.array ?? []).compactMap { choice in
              choice["id"]?.string.map {
                .init(id: $0, label: choice["label"]?.string ?? $0, isDefault: choice["isDefault"]?.bool ?? false)
              }
            },
            isReasoning: option["role"]?.string == "reasoning" || ["effort", "reasoningEffort"].contains(id))
        })
    }
  }

  public static func list(_ json: JSON?) -> [Agent] { (json?.array ?? []).compactMap(Agent.init) }
}

public enum RuntimeMode: String, CaseIterable, Sendable {
  case askFirst = "approval-required"
  case acceptEdits = "auto-accept-edits"
  case auto
  case fullAccess = "full-access"
}

// MARK: - Threads

/// One row of the thread list.
public struct ThreadSummary: Identifiable, Hashable, Sendable {
  public enum Status: String, Sendable { case ready, working, waiting, approval, question, plan, failed, limited }
  public enum Shelf: Sendable { case pinned, active, snoozed, settled }

  public let id: String
  public internal(set) var serverId = ""
  public var projectId: String
  public var title: String
  public var branch: String?
  public var worktree: String?
  public var model: ModelChoice?
  public var mode: RuntimeMode
  public var isPlanning: Bool
  public var status: Status
  public var error: String?
  public var isUnread: Bool
  /// Shown under its parent rather than in the list: a subagent or a side chat.
  public var isChild: Bool
  public var parentId: String?
  /// What this thread itself asks for, with the time it asked.
  var request: (status: Status, date: Date?)? { requestStatus.map { ($0, askedAt) } }
  private var requestStatus: Status?
  private var askedAt: Date?
  private var isSideChat: Bool
  private var isLive: Bool
  private var requestOutlivesRun: Bool
  private var wakesOnAnswer: Bool
  private var runRequestedAt: Date?
  private var runCompletedAt: Date?
  public var isArchived: Bool
  public var isSettled: Bool
  public var createdAt: Date
  public var activeAt: Date
  public var workingSince: Date?
  public var lastMessageAt: Date
  public var settledAt: Date?
  public var pinnedAt: Date?
  public var pinOrder: String?
  public var activeOrder: String?
  public var snoozedUntil: Date?
  private var snoozedAt: Date?
  /// The child thread that `status` speaks for, when a subagent needs the person.
  public private(set) var askingChildId: String?

  init?(_ json: JSON, archived: Bool = false) {
    guard let id = json["id"]?.string, let projectId = json["projectId"]?.string else { return nil }
    self.id = id
    self.projectId = projectId
    title = json["title"]?.string ?? "Untitled"
    branch = json["branch"]?.string
    worktree = json["worktreePath"]?.string
    model = json["modelSelection"].flatMap(ModelChoice.init)
    mode = json["runtimeMode"]?.string.flatMap(RuntimeMode.init) ?? .fullAccess
    isPlanning = json["interactionMode"]?.string == "plan"
    error = json["lastError"]?.string
    let lineage = json["lineage"]
    isSideChat = lineage?["sideChat"]?.bool == true
    isChild = isSideChat || lineage?["relationshipToParent"]?.string == "subagent"
    parentId = lineage?["parentThreadId"]?.string
    let raw = json["status"]?.string ?? "idle"
    let activity = json["activityRunStatus"]
    isLive = activity.map { !$0.isNull } ?? ["preparing", "starting", "running", "waiting"].contains(raw)
    // A parent that is queued, or was not stopped since, still gets a turn to answer its child.
    wakesOnAnswer = raw != "interrupted" && raw != "cancelled"
    askedAt = json["pendingRuntimeRequest"]?["createdAt"]?.date
    requestStatus = json["pendingRuntimeRequest"]?["kind"]?.string.flatMap {
      switch $0 {
      case "auth_refresh": nil
      case "user_input": .question
      default: .approval
      }
    }
    requestOutlivesRun =
      json["pendingRuntimeRequest"]?["userOnly"]?.bool == true
      || (requestStatus == .approval && (json["runningSubagentCount"]?.int ?? 0) > 0)
    runRequestedAt = json["latestRunRequestedAt"]?.date
    runCompletedAt = json["latestRunCompletedAt"]?.date
    isArchived = archived || json["archivedAt"]?.string != nil
    isSettled = json["settledOverride"]?.string == "settled"
    createdAt = json["createdAt"]?.date ?? .distantPast
    activeAt = max(createdAt, json["unsettledAt"]?.date ?? .distantPast)
    workingSince = json["activityRunStartedAt"]?.date
    lastMessageAt = json["latestUserMessageAt"]?.date ?? json["updatedAt"]?.date ?? createdAt
    settledAt = json["settledAt"]?.date
    pinnedAt = json["pinnedAt"]?.date
    pinOrder = json["pinOrderKey"]?.string
    activeOrder = json["activeOrderKey"]?.string
    snoozedUntil = json["snoozedUntil"]?.date
    snoozedAt = json["snoozedAt"]?.date
    status = ThreadSummary.status(json)
    // The latest run finished after the thread was last opened.
    let finished = json["latestRunQuiet"]?.bool == true ? json["lastResultAt"]?.date : json["latestRunCompletedAt"]?.date
    if let finished, let visited = json["lastVisitedAt"]?.date { isUnread = finished > visited } else { isUnread = false }
  }

  /// The same order of precedence T3's own sidebar uses.
  private static func status(_ json: JSON) -> Status {
    let hasBackgroundWork = (json["pendingBackgroundTasks"]?.array ?? []).contains {
      ["subagent", "monitor", "background_task"].contains($0["kind"]?.string ?? "")
    }
    let raw = json["status"]?.string ?? "idle"
    let isParked = hasBackgroundWork && raw != "failed"
    let hasRun = json["latestRunId"]?.string != nil || json["activeProviderThreadId"]?.string != nil
    let runtime: String? = isParked ? "idle" : hasRun ? json["activityRunStatus"]?.string ?? raw : nil
    switch json["pendingRuntimeRequest"]?["kind"]?.string {
    case nil, "auth_refresh": break
    case "user_input": return .question
    default: return .approval
    }
    switch runtime {
    case "running" where json["blockedOnThreadWait"]?.bool == true: return .waiting
    case "preparing", "queued", "starting", "running", "waiting": return .working
    case "idle" where isParked: return .waiting
    case "failed": return json["lastErrorClass"]?.string == "usage_limit" ? .limited : .failed
    default: return json["hasActionableProposedPlan"]?.bool == true ? .plan : .ready
    }
  }

  /// Snoozing an open question or a failure means "later", so only something newer ends the snooze.
  private var raisedHandSinceSnooze: Bool {
    if askingChildId != nil { return true }
    func isNew(_ date: Date?) -> Bool { snoozedAt.map { snoozed in date.map { $0 > snoozed } ?? true } ?? true }
    return switch status {
    case .approval: true
    case .question: isNew(askedAt)
    case .failed, .limited: isNew(runCompletedAt)
    default: false
    }
  }

  /// Marks every thread whose subagent, at any depth, waits for the person. The sidebar hides
  /// subagents, so without this nobody would see them ask.
  static func passUpRequests(_ threads: [String: ThreadSummary]) -> [ThreadSummary] {
    var marked = threads
    for child in threads.values where child.isChild && !child.isArchived {
      guard let request = child.request, child.isLive || child.isSideChat || child.requestOutlivesRun else { continue }
      var seen: Set = [child.id]
      var next = child.parentId
      while let id = next, seen.insert(id).inserted, let parent = threads[id] {
        // A running parent answers its child's questions itself, and an idle one is woken to do so.
        if request.status == .question, !child.isSideChat, parent.isLive || parent.isAboutToAnswer(since: request.date) { break }
        if marked[id]!.status != .approval, request.status == .approval || marked[id]!.status != .question {
          marked[id]!.status = request.status
          marked[id]!.askingChildId = child.id
        }
        next = parent.isChild ? parent.parentId : nil
      }
    }
    return Array(marked.values)
  }

  private func isAboutToAnswer(since date: Date?) -> Bool {
    guard let date else { return false }
    if let runRequestedAt, runRequestedAt >= date { return false }
    return wakesOnAnswer || (runCompletedAt ?? .distantPast) < date
  }

  public func shelf(at now: Date) -> Shelf {
    if let snoozedUntil, snoozedUntil > now, !raisedHandSinceSnooze { return .snoozed }
    if isSettled { return .settled }
    return pinnedAt == nil ? .active : .pinned
  }
}

/// The threads of one server, sorted into the shelves the sidebar shows.
public struct ThreadShelves: Equatable, Sendable {
  public var pinned: [ThreadSummary] = []
  public var active: [ThreadSummary] = []
  public var snoozed: [ThreadSummary] = []
  public var settled: [ThreadSummary] = []

  public init(_ threads: some Sequence<ThreadSummary>, now: Date) {
    for thread in threads where !thread.isArchived && !thread.isChild {
      switch thread.shelf(at: now) {
      case .pinned: pinned.append(thread)
      case .active: active.append(thread)
      case .snoozed: snoozed.append(thread)
      case .settled: settled.append(thread)
      }
    }
    // Rows dragged by hand keep their order key. Threads without one are newer and come first.
    active.sort { Self.ordered($0.activeOrder, $1.activeOrder, keyedFirst: false) ?? Self.newest($0, $1, \.activeAt) }
    pinned.sort { Self.ordered($0.pinOrder, $1.pinOrder, keyedFirst: true) ?? Self.newest($0, $1, \.createdAt) }
    snoozed.sort { ($0.snoozedUntil ?? .distantPast, $0.id) < ($1.snoozedUntil ?? .distantPast, $1.id) }
    settled.sort { Self.newest($0, $1) { $0.settledAt ?? $0.lastMessageAt } }
  }

  private static func newest(_ a: ThreadSummary, _ b: ThreadSummary, _ date: (ThreadSummary) -> Date) -> Bool {
    let (left, right) = (date(a), date(b))
    return left == right ? a.id < b.id : left > right
  }

  private static func ordered(_ a: String?, _ b: String?, keyedFirst: Bool) -> Bool? {
    switch (a, b) {
    case (nil, nil): nil
    case (nil, _): !keyedFirst
    case (_, nil): keyedFirst
    case (let a?, let b?): a == b ? nil : a.utf16.lexicographicallyPrecedes(b.utf16)
    }
  }
}
