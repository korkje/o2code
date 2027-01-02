import Foundation

/// What an agent works towards, turn after turn, until it is reached.
public struct Goal: Hashable, Sendable {
  public var objective: String
  public var status: String
  public var tokens: Double?
  public var budget: Double?
  public var seconds: Double?
  public var checks: Int?

  init?(_ json: JSON?) {
    guard let json, let objective = json["objective"]?.string, let status = json["status"]?.string else { return nil }
    (self.objective, self.status) = (objective, status)
    (tokens, budget, seconds, checks) = (json["tokensUsed"]?.number, json["tokenBudget"]?.number, json["timeUsedSeconds"]?.number, json["checks"]?.int)
  }

  public func title(isWorking: Bool) -> String {
    switch status {
    case "active": isWorking ? "Pursuing goal" : "Goal set"
    case "paused": "Goal paused"
    case "blocked": "Goal blocked"
    case "usage_limited": "Goal hit a usage limit"
    case "budget_limited": "Goal reached its token budget"
    case "complete": "Goal complete"
    default: "Goal"
    }
  }

  /// "12K / 50K tokens · 4m 10s · 2 checks".
  public var usage: String? {
    var parts: [String] = []
    if let tokens, tokens > 0 { parts.append(budget.map { "\(Tokens.short(tokens)) / \(Tokens.short($0)) tokens" } ?? "\(Tokens.short(tokens)) tokens") }
    if let seconds, seconds >= 60 { parts.append(Transcript.format(duration: seconds)) }
    if let checks, checks > 0 { parts.append(checks == 1 ? "1 check" : "\(checks) checks") }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// The server takes no word on a goal from Antigravity, and no resuming from Claude.
  public func canClear(driver: String?) -> Bool { driver != "antigravity" }
  /// Resuming would stop other work, so it waits until there is none.
  public func canResume(driver: String?, isBusy: Bool) -> Bool {
    canClear(driver: driver) && driver != "claudeAgent" && !isBusy && status != "active" && status != "complete"
  }
}

/// Something an agent left running when its turn ended.
public struct LeftRunning: Identifiable, Hashable, Sendable {
  public var id: String
  public var kind: String
  public var words: String?
  public var isAwaited: Bool
  /// Only the person can end it, such as by signing in somewhere.
  public var needsPerson: Bool
  /// The conversation of a subagent.
  public var threadId: String?
  /// The step that started it, by the agent's own name for it.
  var stepId: String

  init?(_ json: JSON) {
    guard let id = json["taskId"]?.string else { return nil }
    self.id = id
    let kind = json["kind"]?.string ?? "background_task"
    self.kind = kind
    let said = json["description"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
    words = said.flatMap { $0.isEmpty ? nil : ["command", "monitor"].contains(kind) ? Entry.unwrapShell($0) : $0 }
    isAwaited = json["awaited"]?.bool == true
    needsPerson = json["needsUserAction"]?.bool == true
    threadId = json["childThreadId"]?.string
    stepId = json["nativeItemId"]?.string ?? id
  }

  /// The agent goes on once it is done. A command may as well be a server it left running.
  var holdsThread: Bool { isAwaited || !["command", "monitor"].contains(kind) }

  private var noun: String {
    switch kind {
    case "subagent": "subagent"
    case "command": "command"
    case "monitor": "monitor"
    default: "background task"
    }
  }

  public var label: String { words ?? noun.prefix(1).uppercased() + noun.dropFirst() }

  public static func verb(_ tasks: [LeftRunning]) -> String { tasks.contains(where: \.holdsThread) ? "Waiting" : "Running" }

  /// "Waiting · npm test", "Running 2 commands and a monitor".
  public static func title(_ tasks: [LeftRunning]) -> String {
    let isWaiting = tasks.contains(where: \.holdsThread)
    let verb = verb(tasks)
    if tasks.count == 1, let words = tasks[0].words { return "\(verb) · \(words)" }
    var counts: [(noun: String, count: Int)] = []
    for task in tasks {
      if let index = counts.firstIndex(where: { $0.noun == task.noun }) { counts[index].count += 1 } else { counts.append((task.noun, 1)) }
    }
    return "\(verb) \(isWaiting ? "on " : "")\(joined(counts.map { $0.count == 1 ? "a \($0.noun)" : "\($0.count) \($0.noun)s" }))"
  }

  /// What they are, with the watches on several pull requests told in one breath.
  public static func list(_ tasks: [LeftRunning]) -> String {
    let watches = tasks.compactMap { task in task.id.hasPrefix("pull-request-watch:") ? task.id.firstMatch(of: /#\d+$/).map { String($0.0) } : nil }
    guard watches.count > 1 else { return tasks.map(\.label).joined(separator: ", ") }
    let others = tasks.filter { !$0.id.hasPrefix("pull-request-watch:") }.map(\.label)
    return (["Watching pull requests \(joined(watches))"] + others).joined(separator: ", ")
  }

  private static func joined(_ parts: [String]) -> String {
    parts.count < 2 ? parts.joined() : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
  }
}

/// A Stop that the agent has not finished yet.
public struct Stopping: Equatable, Sendable {
  public var runId: String
  public var since: Date?
  /// It did not confirm in time, and may have to be ended by force.
  public var isUnanswered: Bool
}

extension ThreadDetail {
  public var stopping: Stopping? {
    let active = activeRun
    guard let run = active ?? runs.values.filter({ !$0.isQueued }).max(by: { $0.ordinal < $1.ordinal }) else { return nil }
    let own = entries.filter { $0.runId == run.id && $0.status != "cancelled" }
    if own.contains(where: { if case .stopped = $0.mark { true } else { false } }) { return nil }
    guard let asked = own.last(where: { $0.stopRequest != nil }), let request = asked.stopRequest else { return nil }
    // Once the turn is over, only a Stop of what it left running still counts.
    guard active != nil || request.unresponsiveSince != nil else { return nil }
    return Stopping(runId: run.id, since: asked.startedAt, isUnanswered: request.unresponsiveSince != nil)
  }

  public func started(_ task: LeftRunning) -> Date? { entries.last { ($0.nativeId ?? $0.id) == task.stepId }?.startedAt }

  /// The agent's latest list of tasks.
  public var tasks: [Entry.Step] {
    for entry in entries.reversed() {
      guard case .steps(let steps) = entry.content, !steps.isEmpty else { continue }
      // Nobody closes the list when a turn ends in the middle of a step.
      if runs.values.contains(where: \.isActive) { return steps }
      return steps.map { Entry.Step(text: $0.text, state: $0.state == .running ? .pending : $0.state) }
    }
    return []
  }
}

/// What an agent holds of the conversation.
public struct Memory: Equatable, Sendable {
  public var tokens: Double
  public var at: Date
  /// Claude reads it again at a fraction of the price for this long.
  public var isCheapUntil: Date
}

extension ThreadDetail {
  mutating func track(memory turn: JSON) {
    guard let usage = turn["tokenUsage"], let tokens = usage["usedTokens"]?.number, let at = usage["updatedAt"]?.date, at >= memory?.at ?? .distantPast else { return }
    memory = Memory(tokens: tokens, at: at, isCheapUntil: at.addingTimeInterval(usage["promptCacheTtlMs"]?.number.map { $0 / 1000 } ?? 70 * 60))
  }

  /// The memory a new message makes the agent read again at full price, when that is a lot of it.
  public func staleMemory(at now: Date) -> Memory? {
    guard activeRun == nil, queued.isEmpty, let memory, memory.tokens >= 200_000, memory.isCheapUntil <= now else { return nil }
    return entries.contains { $0.isCompaction && $0.status == "completed" && ($0.completedAt ?? .distantPast) > memory.at } ? nil : memory
  }

  /// The turn that was cut short and can go on where it was.
  public var resumable: Run? {
    let ran = runs.values.filter { !$0.holdsMessage && $0.status != "rolled_back" }.max { $0.ordinal < $1.ordinal }
    guard activeRun == nil, let ran, !forgetful.contains(ran.agentId ?? "") else { return nil }
    let isLimited = ran.status == "failed" && entries.contains { $0.runId == ran.id && $0.isLimit }
    return ran.status == "interrupted" || isLimited ? ran : nil
  }
}

extension Command {
  /// Ends the agent's process when it does not answer a Stop.
  public static func forceStop(threadId: String, runId: String) -> Request {
    Request(method: "orchestration.forceStopThread", payload: ["threadId": .string(threadId), "runId": .string(runId)])
  }
}
