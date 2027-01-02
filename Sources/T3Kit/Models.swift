import Foundation

public struct Project: Identifiable, Hashable, Sendable {
  public let id: String
  public internal(set) var serverId = ""
  public var title: String
  public var path: String
  public var defaultModel: ModelChoice?
  /// Where new threads start, "local" or "worktree", from before T3 kept it among the settings.
  var defaultWorkspace: String?
  public var isArchived: Bool
  /// The home of threads without a project.
  public private(set) var isScratch: Bool
  public var createdAt: Date
  /// Chosen in T3 Code. Without one, T3 shows an image from the project, else letters from its name.
  public var icon: ProjectIcon?
  /// The image file chosen for the project. Without one, the server looks for a likely file.
  public var imagePath: String?
  /// The same for clones of one repository on different machines.
  public internal(set) var repository: String?
  /// Where the repository was cloned from, and its top folder on that machine.
  public private(set) var remote: String?
  public private(set) var repositoryRoot: String?

  /// Few servers say that a project is the home of threads without one, but all of them say which folder that is.
  mutating func isHome(at root: String) {
    func trimmed(_ path: String) -> String { path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path }
    guard !isScratch, trimmed(path) == trimmed(root) else { return }
    isScratch = true
    if icon == nil, imagePath == nil { icon = .noProject }
  }

  /// Changes often come without the repository details, and a later snapshot adds them.
  mutating func takeRepository(from other: Project) {
    (repository, remote, repositoryRoot) = (other.repository, other.remote, other.repositoryRoot)
  }

  init?(_ json: JSON) {
    guard let id = json["id"]?.string else { return nil }
    self.id = id
    title = json["title"]?.string ?? "Untitled"
    icon = json["projectIcon"].flatMap(ProjectIcon.init)
    imagePath = json["faviconPath"]?.string
    let identity = json["repositoryIdentity"]
    repository = identity?["canonicalKey"]?.string
    remote = identity?["origin"]?["remoteUrl"]?.string ?? identity?["locator"]?["remoteUrl"]?.string
    repositoryRoot = identity?["rootPath"]?.string
    isScratch = json["isScratch"]?.bool == true
    if isScratch {
      if json["hasCustomTitle"]?.bool != true { title = "No project" }
      if icon == nil, imagePath == nil { icon = .noProject }
    }
    path = json["workspaceRoot"]?.string ?? ""
    defaultModel = json["defaultModelSelection"].flatMap(ModelChoice.init)
    defaultWorkspace = json["defaultThreadEnvMode"]?.string
    isArchived = json["archivedAt"]?.string != nil
    createdAt = json["createdAt"]?.date ?? .distantPast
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
      public var detail: String?

      public init(id: String, label: String, isDefault: Bool, detail: String? = nil) {
        (self.id, self.label, self.isDefault, self.detail) = (id, label, isDefault, detail)
      }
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
                .init(id: $0, label: choice["label"]?.string ?? $0, isDefault: choice["isDefault"]?.bool ?? false, detail: choice["description"]?.string)
              }
            },
            isReasoning: option["role"]?.string == "reasoning" || ["effort", "reasoningEffort"].contains(id))
        })
    }
  }

  /// Up to two letters that tell this agent from others of the same kind, such as "W" for "Claude Work".
  public func badge(among agents: [Agent]) -> String? {
    let alike = agents.filter { $0.driver == driver }
    guard alike.count > 1 else { return nil }
    func words(_ name: String) -> [String] { name.split { !$0.isLetter && !$0.isNumber }.map(String.init) }
    let shared = alike.map { Set(words($0.name)) }.reduce(Set(words(name))) { $0.intersection($1) }
    let letters = words(name).filter { !shared.contains($0) }.compactMap(\.first).prefix(2)
    return letters.isEmpty ? nil : String(letters).uppercased()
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

/// A pull request that belongs to a thread.
public struct LinkedPullRequest: Hashable, Sendable {
  public enum State: String, Sendable { case open, closed, merged }
  public let repository: String
  public let number: Int
  public let url: String
  /// The rest is known once the server has looked it up.
  public let title: String?
  public let state: State?
  public let isDraft: Bool

  init?(_ json: JSON) {
    guard let repository = json["repository"]?.string, let number = json["number"]?.int, let url = json["url"]?.string else { return nil }
    (self.repository, self.number, self.url) = (repository, number, url)
    let snapshot = json["snapshot"]
    title = snapshot?["title"]?.string
    state = snapshot?["state"]?.string.flatMap(State.init)
    isDraft = snapshot?["isDraft"]?.bool == true
  }

  /// Those a person hid are left out, also when the branch would bring them back.
  static func of(_ thread: JSON) -> [LinkedPullRequest] {
    let links = thread["pullRequests"]?.array ?? []
    var known = Set(links.compactMap { $0["url"]?.string })
    var found = links.filter { $0["source"]?.string != "stack-dismissed" }.compactMap(LinkedPullRequest.init)
    for key in ["linkedPullRequest", "branchPullRequest"] {
      if let link = thread[key].flatMap(LinkedPullRequest.init), known.insert(link.url).inserted { found.append(link) }
    }
    return found
  }
}

/// An issue that belongs to a thread.
public struct LinkedIssue: Hashable, Sendable {
  public let key: String
  public let title: String
  public let url: String

  init?(_ json: JSON) {
    guard let key = json["displayKey"]?.string, let url = json["url"]?.string else { return nil }
    (self.key, title, self.url) = (key, json["title"]?.string ?? key, url)
  }
}

/// What an agent left running when its turn ended.
struct BackgroundWork {
  /// The agent goes on when it is done. Commands and monitors are as often a dev server or a watch on
  /// a pull request, so they count only when the agent says that it waits for them.
  let holdsThread: Bool
  /// Only the person can end it, such as by signing in somewhere.
  let needsPerson: Bool
  let askedAt: Date?

  init(_ thread: JSON) {
    let tasks = thread["pendingBackgroundTasks"]?.array ?? []
    holdsThread = tasks.contains { $0["awaited"]?.bool == true || !["command", "monitor"].contains($0["kind"]?.string ?? "") }
    let marked = tasks.filter { $0["needsUserAction"]?.bool == true }
    needsPerson = !marked.isEmpty
    askedAt = marked.compactMap { $0["needsUserActionAt"]?.date }.max()
  }
}

/// One row of the thread list.
public struct ThreadSummary: Identifiable, Hashable, Sendable {
  public enum Status: String, Sendable { case ready, working, waiting, approval, question, plan, failed, limited }
  public enum Shelf: String, CaseIterable, Sendable { case pinned, active, working, snoozed, settled }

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
  /// The thread this one was split off from with its conversation, while staying a thread of its own.
  public private(set) var forkedFromId: String?
  /// What this thread itself asks for, with the time it asked.
  var request: (status: Status, date: Date?)? { requestStatus.map { ($0, askedAt) } }
  private var requestStatus: Status?
  var askedAt: Date?
  public private(set) var isSideChat: Bool
  private var isLive: Bool
  private var requestOutlivesRun: Bool
  /// No agent can answer for the person.
  private var isForPersonOnly: Bool
  /// There is no question to answer, only something to do elsewhere.
  public private(set) var needsAction: Bool
  private var wakesOnAnswer: Bool
  private var runRequestedAt: Date?
  var runCompletedAt: Date?
  public var isArchived: Bool
  public var isSettled: Bool
  public var createdAt: Date
  public var activeAt: Date
  public var workingSince: Date?
  public var lastMessageAt: Date
  /// The latest message, or the latest start or end of a turn.
  public private(set) var activityAt: Date
  /// Since when the thread waits for what its agent left running.
  public var waitingSince: Date? { status == .waiting ? runCompletedAt : nil }
  /// What a row in the list says. A failure the person has opened steps back, as an answer does.
  public var rowStatus: Status { status == .failed && failureIsSeen ? .ready : status }
  private var failureIsSeen: Bool
  /// The person stopped the latest turn, or it was one that reports nothing.
  private(set) var isQuiet = false
  /// The latest turn only answered a line from background work.
  private(set) var isWakeCompletion = false
  /// A monitor of such a turn still runs, so the thread is not done yet.
  private(set) var monitorHolds = false
  /// The thread is being set up before its agent starts.
  public private(set) var isPreparing: Bool
  public var settledAt: Date?
  public var pinnedAt: Date?
  public var pinOrder: String?
  public var activeOrder: String?
  private var activeOrderedAt: Date?
  private var hasPlan: Bool
  public var snoozedUntil: Date?
  private var snoozedAt: Date?
  private var unsettledAt: Date?
  /// There is an answer that can count as unread.
  public var canBeUnread: Bool
  /// The server is writing a new title.
  public var isRetitling: Bool
  public private(set) var pullRequests: [LinkedPullRequest]
  public private(set) var issues: [LinkedIssue]
  public private(set) var runningSubagents: Int
  /// The agent works on until it has reached a goal it was given.
  public var hasGoal: Bool { goal?.status == "active" }
  public private(set) var goal: Goal?
  /// What the agent left running. While a turn runs, the server leaves out what belongs to it.
  public private(set) var background: [LeftRunning]
  private var visitedAt: Date?
  /// Taken off where groups are not shown.
  public var group: ThreadGroup?
  /// The agents that had the thread before, by id, the first one first.
  public private(set) var earlierAgents: [String]
  /// The child thread that `status` speaks for, when a subagent needs the person.
  public private(set) var askingChildId: String?
  public private(set) var moveFacts: MoveFacts
  /// The thread is moving to another machine, or has moved there.
  public var departure: Departure? { moveFacts.departure }

  /// Its agent runs inside that of its parent, which alone can stop it.
  public private(set) var isInner: Bool
  /// Words that T3 Code, or an agent, filed it under.
  public private(set) var tags: [String]

  init?(_ json: JSON, archived: Bool = false) {
    guard let id = json["id"]?.string, let projectId = json["projectId"]?.string else { return nil }
    self.id = id
    self.projectId = projectId
    title = json["title"]?.string ?? "Untitled"
    isInner = json["creationSource"]?.string == "provider"
    tags = (json["tags"]?.array ?? []).compactMap(\.string)
    branch = json["branch"]?.string
    worktree = json["worktreePath"]?.string
    model = json["modelSelection"].flatMap(ModelChoice.init)
    mode = json["runtimeMode"]?.string.flatMap(RuntimeMode.init) ?? .fullAccess
    isPlanning = json["interactionMode"]?.string == "plan"
    error = json["lastError"]?.string
    let lineage = json["lineage"]
    isSideChat = lineage?["sideChat"]?.bool == true
    isChild = isSideChat || lineage?["relationshipToParent"]?.string == "subagent" || lineage?["workflowStep"]?.bool == true
    parentId = lineage?["parentThreadId"]?.string
    if !isChild, lineage?["relationshipToParent"]?.string == "fork" {
      forkedFromId = (json["forkedFrom"]?["type"]?.string == "run" ? json["forkedFrom"]?["threadId"]?.string : nil) ?? parentId
    }
    pullRequests = LinkedPullRequest.of(json)
    issues = (json["issues"]?.array ?? []).compactMap(LinkedIssue.init)
    runningSubagents = json["runningSubagentCount"]?.int ?? 0
    goal = Goal(json["goal"])
    self.background = (json["pendingBackgroundTasks"]?.array ?? []).compactMap(LeftRunning.init)
    visitedAt = json["lastVisitedAt"]?.date
    group = json["group"].flatMap(ThreadGroup.init)
    moveFacts = MoveFacts(json, archived: archived)
    earlierAgents = (json["providerInstanceHistory"]?.array ?? []).compactMap(\.string).filter { [current = model?.agentId] in $0 != current }
    let raw = json["status"]?.string ?? "idle"
    let activity = json["activityRunStatus"]
    isLive = activity.map { !$0.isNull } ?? ["preparing", "starting", "running", "waiting"].contains(raw)
    // A parent that is queued, or was not stopped since, still gets a turn to answer its child.
    wakesOnAnswer = raw != "interrupted" && raw != "cancelled"
    let background = BackgroundWork(json)
    let asked: Status? = json["pendingRuntimeRequest"]?["kind"]?.string.flatMap {
      switch $0 {
      case "auth_refresh": nil
      case "user_input": .question
      default: .approval
      }
    }
    requestStatus = asked ?? (background.needsPerson ? .question : nil)
    askedAt = [json["pendingRuntimeRequest"]?["createdAt"]?.date, background.askedAt].compactMap(\.self).max()
    needsAction = asked == nil && background.needsPerson
    isForPersonOnly = json["pendingRuntimeRequest"]?["userOnly"]?.bool == true || background.needsPerson
    requestOutlivesRun =
      isForPersonOnly
      || (requestStatus == .approval && (json["runningSubagentCount"]?.int ?? 0) > 0)
    runRequestedAt = json["latestRunRequestedAt"]?.date
    runCompletedAt = json["latestRunCompletedAt"]?.date
    isArchived = archived || json["archivedAt"]?.string != nil
    isSettled = json["settledOverride"]?.string == "settled"
    createdAt = json["createdAt"]?.date ?? .distantPast
    activeAt = max(createdAt, json["unsettledAt"]?.date ?? .distantPast)
    workingSince = json["activityRunStartedAt"]?.date
    lastMessageAt = json["latestUserMessageAt"]?.date ?? json["updatedAt"]?.date ?? createdAt
    let runStartedAt = json["latestRunStartedAt"]?.date
    activityAt = [json["latestUserMessageAt"]?.date, runRequestedAt, runStartedAt, runCompletedAt].compactMap(\.self).max() ?? lastMessageAt
    if let failed = runCompletedAt ?? runStartedAt ?? runRequestedAt, let visited = json["lastVisitedAt"]?.date { failureIsSeen = failed <= visited } else { failureIsSeen = false }
    isPreparing = (json["activityRunStatus"]?.string ?? raw) == "preparing"
    settledAt = json["settledAt"]?.date
    pinnedAt = json["pinnedAt"]?.date
    pinOrder = json["pinOrderKey"]?.string
    activeOrder = json["activeOrderKey"]?.string
    activeOrderedAt = json["activeOrderAt"]?.date
    hasPlan = json["hasActionableProposedPlan"]?.bool == true
    snoozedUntil = json["snoozedUntil"]?.date
    snoozedAt = json["snoozedAt"]?.date
    unsettledAt = json["unsettledAt"]?.date
    canBeUnread = json["latestRunCompletedAt"]?.date != nil && wakesOnAnswer && !isLive && json["latestRunQuiet"]?.bool != true
    isRetitling = json["titleRegeneration"]?.object != nil
    status = ThreadSummary.status(json)
    isQuiet = json["latestRunStopRequested"]?.bool == true || json["latestRunQuiet"]?.bool == true
    isWakeCompletion = json["latestRunBackgroundWake"]?.bool == true
    // A pull request watch wakes only on news, so it holds nothing here.
    monitorHolds = isWakeCompletion && (json["pendingBackgroundTasks"]?.array ?? []).contains {
      $0["kind"]?.string == "monitor" && $0["taskId"]?.string?.hasPrefix("pull-request-watch:") != true
    }
    // The latest run finished after the thread was last opened.
    let finished = json["latestRunQuiet"]?.bool == true ? json["lastResultAt"]?.date : json["latestRunCompletedAt"]?.date
    if let finished, let visited = json["lastVisitedAt"]?.date { isUnread = finished > visited } else { isUnread = false }
  }

  /// One from a file, for a test run.
  public static func made(_ json: JSON) -> ThreadSummary? { ThreadSummary(json) }

  /// The same order of precedence T3's own sidebar uses.
  private static func status(_ json: JSON) -> Status {
    let background = BackgroundWork(json)
    let raw = json["status"]?.string ?? "idle"
    let isParked = background.holdsThread && raw != "failed"
    let hasRun = json["latestRunId"]?.string != nil || json["activeProviderThreadId"]?.string != nil
    let runtime: String? = isParked ? "idle" : hasRun ? json["activityRunStatus"]?.string ?? raw : nil
    switch json["pendingRuntimeRequest"]?["kind"]?.string {
    case nil, "auth_refresh": if background.needsPerson { return .question }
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

  /// It came back from a snooze, and the person has not opened it since.
  public func hasWoken(at now: Date) -> Bool {
    guard let snoozedUntil, !isSettled else { return false }
    // What ended the snooze early still counts once its time has passed.
    let raised = raisedHandSinceSnooze ? [askedAt, runCompletedAt].compactMap(\.self).max() ?? snoozedAt : nil
    guard let wokeAt = raised ?? (snoozedUntil <= now ? snoozedUntil : nil) else { return false }
    return visitedAt.map { $0 < wokeAt } ?? true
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
        if request.status == .question, !child.isSideChat, !child.isForPersonOnly, parent.isLive || parent.isAboutToAnswer(since: request.date) { break }
        if marked[id]!.status != .approval, request.status == .approval || marked[id]!.status != .question {
          marked[id]!.status = request.status
          marked[id]!.askingChildId = child.id
          marked[id]!.needsAction = child.needsAction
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
    if pinnedAt != nil { return .pinned }
    return isWorking ? .working : .active
  }

  /// A thread that waits for the person would wake at once.
  public var canSnooze: Bool { status != .approval && askingChildId == nil }

  /// What puts the thread back as it is now, after settling, snoozing or unpinning it. The order
  /// matters: the server keeps no active place for a pinned thread, and pinning ends a snooze.
  public func undo(settling: Bool = false, snoozing: Bool = false, unpinning: Bool = false, now: Date = .now) -> [Command] {
    let snooze = shelf(at: now) == .snoozed ? snoozedUntil.map { [Command.snooze(threadId: id, until: $0)] } ?? [] : []
    if snoozing { return snooze.isEmpty ? [.unsnooze(threadId: id)] : snooze }
    let pin = Command.pin(threadId: id, key: pinOrder)
    if unpinning { return [pin] + snooze }
    guard settling else { return [] }
    let place = activeOrder.map { [Command.reorderActive(threadId: id, key: $0)] } ?? []
    return [.unsettle(threadId: id, restoring: unsettledAt.map(JSON.date) ?? .null)] + place + (pinnedAt == nil ? [] : [pin]) + snooze
  }

  /// Busy without needing the person. A plan that is ready for them counts as needing them.
  private var isWorking: Bool { status == .working || (status == .waiting && (isLive || !(isPlanning && hasPlan))) }

  /// Where the thread belongs in the active list. The latest activity comes first. A row that was
  /// dragged by hand keeps its place until something newer happens in it. T3 writes both as text
  /// that sorts the same way, so they can be mixed.
  var activeKey: String {
    let latest = [activeAt, runRequestedAt, runCompletedAt].compactMap(\.self).max() ?? activeAt
    return arrangedKey(since: latest) ?? Self.orderKey(latest)
  }

  /// The place it was dragged to, unless something newer has happened.
  private func arrangedKey(since latest: Date) -> String? {
    guard let activeOrder, let activeOrderedAt, latest <= activeOrderedAt else { return nil }
    // It can be at the top for as long as nothing newer happens elsewhere, but not longer.
    return max(activeOrder, Self.orderKey(activeOrderedAt + 60))
  }

  /// When the first thread of a group last came back, seen from when the group got its second thread.
  /// Only the latest run is known, so one after that hides the earlier ones.
  private func placedAt(_ formedAt: Date?) -> Date {
    guard let formedAt else { return activeAt }
    let run = max(runRequestedAt ?? .distantPast, runCompletedAt ?? .distantPast)
    return max(activeAt, min(run, formedAt))
  }

  /// Sort keys for the active shelf. Runs move a thread to the top only where busy threads have a
  /// section of their own to come back from.
  static func activeKeys(_ threads: [ThreadSummary], among context: [ThreadSummary], followsRuns: Bool) -> [ThreadMove.Row: String] {
    var keys = Dictionary(
      threads.map { ($0.row, followsRuns ? $0.activeKey : $0.activeOrder ?? orderKey($0.activeAt)) }, uniquingKeysWith: { first, _ in first })
    let grouped = GroupOrder.keys(
      threads, among: context,
      own: { thread, formedAt in followsRuns ? thread.arrangedKey(since: thread.placedAt(formedAt)) : thread.activeOrder },
      first: { thread, formedAt in orderKey(followsRuns ? thread.placedAt(formedAt) : thread.activeAt) },
      movedAt: { $0.activeOrderedAt ?? .distantPast })
    for case (let row, let key?) in grouped { keys[row] = key }
    return keys
  }

  /// Ten letters that count down as time goes up.
  static func orderKey(_ date: Date) -> String {
    let last = 141_167_095_653_375  // 26^10 - 1
    var rest = last - min(max(Int((date.timeIntervalSince1970 * 1000).rounded()), 0), last)
    var letters: [UInt8] = []
    for _ in 0..<10 {
      letters.append(97 + UInt8(rest % 26))
      rest /= 26
    }
    return "0" + String(decoding: letters.reversed(), as: UTF8.self) + "n"
  }
}

/// Threads sorted into the shelves the sidebar shows, in T3's own order.
public struct ThreadShelves: Equatable, Sendable {
  public private(set) var pinned: [ThreadSummary] = []
  public private(set) var active: [ThreadSummary] = []
  public private(set) var working: [ThreadSummary] = []
  public private(set) var snoozed: [ThreadSummary] = []
  public private(set) var settled: [ThreadSummary] = []
  /// What the active shelf is sorted by.
  private(set) var activeKeys: [ThreadMove.Row: String] = [:]

  /// Without a section for busy threads, they stay among the active ones. Those in a group always do.
  public init(_ threads: [ThreadSummary], now: Date, separatesWorking: Bool = true) {
    for thread in threads where !thread.isArchived && !thread.isChild {
      switch thread.shelf(at: now) {
      case .pinned: pinned.append(thread)
      case .active: active.append(thread)
      case .working: if separatesWorking, thread.group == nil { working.append(thread) } else { active.append(thread) }
      case .snoozed: snoozed.append(thread)
      case .settled: settled.append(thread)
      }
    }
    joinPinnedGroups()
    let everyone = threads.filter { !$0.isArchived && !$0.isChild }
    let keys = ThreadSummary.activeKeys(active, among: everyone, followsRuns: separatesWorking)
    activeKeys = keys
    active.sort { (a, b) in
      let (left, right) = (keys[a.row]!, keys[b.row]!)
      return left == right ? (a.id, a.serverId) < (b.id, b.serverId) : OrderKey.precedes(left, right)
    }
    sortPinned()
    working.sort { Self.newest($0, $1, \.lastMessageAt) }
    snoozed.sort { ($0.snoozedUntil ?? .distantPast, $0.id) < ($1.snoozedUntil ?? .distantPast, $1.id) }
    settled.sort { Self.newest($0, $1) { $0.settledAt ?? $0.lastMessageAt } }
  }

  /// Threads with a place come first, then the newest. A group without one stands where its oldest thread would.
  private mutating func sortPinned() {
    let grouped = GroupOrder.keys(pinned, among: pinned, own: { thread, _ in thread.pinOrder }, first: { _, _ in nil }, movedAt: { _ in .distantPast })
    let keys = Dictionary(pinned.map { ($0.row, grouped[$0.row] ?? $0.pinOrder) }, uniquingKeysWith: { first, _ in first })
    var oldest: [String: Date] = [:]
    for thread in pinned where keys[thread.row]! == nil {
      if let id = thread.group?.id { oldest[id] = min(oldest[id] ?? .distantFuture, thread.createdAt) }
    }
    pinned.sort { a, b in
      if let isFirst = Self.ordered(keys[a.row]!, keys[b.row]!) { return isFirst }
      if keys[a.row]! == nil {
        let (left, right) = (a.group.flatMap { oldest[$0.id] } ?? a.createdAt, b.group.flatMap { oldest[$0.id] } ?? b.createdAt)
        if left != right { return left > right }
        if a.group?.id != b.group?.id { return (a.group?.id ?? "") < (b.group?.id ?? "") }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
      }
      return (a.id, a.serverId) < (b.id, b.serverId)
    }
  }

  /// One pinned thread keeps its whole group among the pinned ones.
  private mutating func joinPinnedGroups() {
    let groups = Set(pinned.compactMap { $0.group?.id })
    guard !groups.isEmpty else { return }
    func isJoining(_ thread: ThreadSummary) -> Bool { thread.group.map { groups.contains($0.id) } ?? false }
    pinned += active.filter(isJoining)
    active.removeAll(where: isJoining)
  }

  mutating func remove(_ row: ThreadMove.Row) -> ThreadSummary? {
    for list in [\ThreadShelves.pinned, \.active, \.working, \.snoozed, \.settled] {
      if let index = self[keyPath: list].firstIndex(where: { $0.row == row }) { return self[keyPath: list].remove(at: index) }
    }
    return nil
  }

  mutating func insert(_ thread: ThreadSummary, in shelf: ThreadSummary.Shelf, at index: Int) {
    switch shelf {
    case .pinned: pinned.insert(thread, at: index)
    case .active: active.insert(thread, at: index)
    case .working: working.insert(thread, at: index)
    case .snoozed: snoozed.insert(thread, at: index)
    case .settled: settled.insert(thread, at: index)
    }
  }

  public subscript(shelf: ThreadSummary.Shelf) -> [ThreadSummary] {
    switch shelf {
    case .pinned: pinned
    case .active: active
    case .working: working
    case .snoozed: snoozed
    case .settled: settled
    }
  }

  private static func newest(_ a: ThreadSummary, _ b: ThreadSummary, _ date: (ThreadSummary) -> Date) -> Bool {
    let (left, right) = (date(a), date(b))
    return left == right ? a.id < b.id : left > right
  }

  private static func ordered(_ a: String?, _ b: String?) -> Bool? {
    switch (a, b) {
    case (nil, nil): nil
    case (nil, _): false
    case (_, nil): true
    case (let a?, let b?): a == b ? nil : a.utf16.lexicographicallyPrecedes(b.utf16)
    }
  }
}
