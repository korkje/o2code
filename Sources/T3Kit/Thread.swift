import Foundation

/// One entry of a thread's history: a message, a command, a file change and so on.
public struct Entry: Identifiable, Equatable, Sendable {
  public struct Step: Equatable, Sendable {
    public enum State: String, Sendable { case pending, running, completed }
    public var text: String
    public var state: State
  }

  public struct File: Equatable, Sendable {
    public var path: String
    public var added: Int
    public var removed: Int
  }

  public struct Attachment: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var mimeType: String
    public var isImage: Bool
    public var bytes: Int?
    /// Film or sound.
    public var isPlayable: Bool { mimeType.hasPrefix("video/") || mimeType.hasPrefix("audio/") }
  }

  /// What a name in the person's message stands for, by the id in its link.
  public enum Reference: Equatable, Sendable {
    case attachment(String), thread(String), page(String)
    /// A file, with the line when there is one.
    case file(String)

    init?(_ record: JSON) {
      if let id = record["attachmentId"]?.string { self = .attachment(id)
      } else if let page = record["pullRequest"]?["url"]?.string ?? record["pageUrl"]?.string { self = .page(page)
      } else if let path = record["path"]?.string ?? record["filePath"]?.string { self = .file(path)
      } else if let id = record["threadId"]?.string ?? record["citation"]?["threadId"]?.string { self = .thread(id)
      } else { return nil }
    }
  }

  public enum Content: Equatable, Sendable {
    case user(String, attachments: [Attachment])
    case assistant(String)
    case reasoning(String)
    case command(String, output: String?, exitCode: Int?)
    case fileChange([File])
    case search(String)
    case tool(String, detail: String?)
    case steps([Step])
    case plan(String)
    case approval(requestId: String)
    case question(requestId: String)
    /// An agent waits for a password or key.
    case secret
    case checkpoint([File])
    /// `threadId` leads to its own conversation, when it has one.
    case subagent(String, threadId: String?)
    case notice(String)
    case error(String)
    /// An agent asks to move its thread to another machine.
    case moveRequest
    /// An agent asks to link a machine, or to send a report to the makers of T3 Code.
    case linkRequest, feedbackRequest
    /// A row type this version does not draw yet.
    case unknown(String)
  }

  /// Who sent a message that the person did not write.
  public enum Sender: Equatable, Sendable {
    /// Another agent. Its thread is known unless it came in some other way, and has an environment when it is on another machine.
    case agent(threadId: String?, environmentId: String?, title: String?)
    case schedule
    /// The script of a workflow, which opens its thread.
    case workflow(name: String)
    case t3Code

    init?(_ json: JSON) {
      if json["context"]?["guest"]?.isNull == false { return nil }
      if json["scheduledTaskId"]?.string != nil { self = .schedule; return }
      guard json["createdBy"]?.string == "agent" else { return nil }
      if json["creationSource"]?.string == "server" { self = .t3Code; return }
      let linked = json["linkedSender"]
      self = .agent(
        threadId: linked?["threadId"]?.string ?? json["senderThreadId"]?.string, environmentId: linked?["environmentId"]?.string,
        title: linked?["title"]?.string)
    }
  }

  public let id: String
  /// Nil for what the person wrote.
  public var sender: Sender?
  /// The server that an agent's notice asks to sign in to, with the agent's own thread.
  public var signIn: (server: String, threadId: String)? { signInServer.flatMap { server in signInThread.map { (server, $0) } } }
  private var signInServer: String?
  private var signInThread: String?
  /// What an agent asks the person for, as the server wrote it, while it waits.
  public private(set) var request: JSON?
  /// Shown as one line until it is opened, so what the person wrote is easy to find.
  public var isFolded: Bool { sender != nil && sender != .t3Code }
  /// Who wrote it, when that was a guest.
  public var guest: String?
  public var delivery: Delivery?
  public var references: [String: Reference] = [:]
  /// The agent starts afresh with this message and remembers nothing from before.
  public var startsFresh = false
  public var modelSwitch: ModelSwitch?
  /// Where the thread was before, on the message that goes on with it here.
  public var movedFrom: Related?
  public var mark: Mark?
  public var stopRequest: StopRequest?
  /// The thread it was made in. A fork shows entries of the thread it came from.
  public var threadId: String?
  public var runId: String?
  /// The message this entry shows, for quoting it.
  public var messageId: String?
  /// What the agent itself calls it.
  var nativeId: String?
  public var ordinal: Double
  public var isLocal: Bool
  public var isQueued: Bool
  public var status: String
  public var isStreaming: Bool
  public var title: String?
  public var startedAt: Date?
  public var completedAt: Date?
  public var content: Content
  /// Names the plan of a `plan` entry, for the turn that carries it out.
  public var planId: String?
  /// What a tool made to be looked at in the thread: T3's `htmlRender` or `t3McpApp`, by that name.
  public var visual: JSON?
  /// Set for commands, edits, searches, tools and thoughts.
  public var work: Work?
  /// Words an agent showed the person with a tool while its turn went on.
  public private(set) var isShownMidway = false
  /// Set on the line that says the agent's memory was cut down.
  public var isCompaction = false
  /// A notice that stands for itself, also once its turn is done.
  var isLasting = false
  /// Set on an error that a waiting period cures.
  public var isLimit = false
  /// The message a person started or queued a turn with, rather than one given to a running turn.
  public var startsTurn: Bool

  public var failed: Bool { status == "failed" }
  public var isRunning: Bool { status == "running" || status == "pending" }

  init?(_ json: JSON, isLocal: Bool = true) {
    guard let id = json["id"]?.string, let type = json["type"]?.string else { return nil }
    self.id = id
    self.isLocal = isLocal
    threadId = json["threadId"]?.string
    runId = json["runId"]?.string
    messageId = json["messageId"]?.string
    nativeId = json["nativeItemRef"]?["nativeId"]?.string
    ordinal = json["ordinal"]?.number ?? 0
    status = json["status"]?.string ?? ""
    isStreaming = json["streaming"]?.bool ?? false
    isQueued = json["inputIntent"]?.string == "queued_turn"
    startsTurn = isQueued || json["inputIntent"]?.string == "turn_start"
    planId = json["planId"]?.string
    isLimit = json["failure"]?["class"]?.string == "usage_limit"
    title = json["title"]?.string
    startedAt = json["startedAt"]?.date
    completedAt = json["completedAt"]?.date
    let text = json["text"]?.string ?? ""
    work = Work(json, type: type, status: status)
    isCompaction = type == "compaction"
    mark = Self.mark(json, type: type)
    isLasting = mark != nil || ["link_request", "feedback_request"].contains(type) || type == "notification" || type == "run_interrupt_result" || type == "secret_request" || type == "handoff_request"
    switch type {
    case "user_message":
      sender = Sender(json)
      // Older versions of T3 Code put this in the text.
      let words = sender == nil ? text : text.replacing(/^\[Triggered by schedule task: [^\r\n]+\]\r?\n\r?\n/, with: "")
      if words != text { sender = .schedule }
      if json["workflowScript"]?.bool == true { sender = .workflow(name: Self.workflowName(text)) }
      let guestWords = json["context"]?["guest"]
      guest = guestWords?["name"]?.string
      delivery = Self.delivery(json, status: status)
      for record in json["context"]?["records"]?.array ?? [] {
        if let id = record["contextId"]?.string { references[id] = Reference(record) }
      }
      startsFresh = json["freshContext"]?.bool == true
      if let from = json["modelSwitch"]?["from"].flatMap(ModelChoice.init), let to = json["modelSwitch"]?["to"].flatMap(ModelChoice.init) { modelSwitch = ModelSwitch(from: from, to: to) }
      if messageId?.wholeMatch(of: /thread:import:[0-9a-f]+:continue/) != nil { movedFrom = Related(json["linkedSender"]) }
      let isScript = if case .workflow = sender { true } else { false }
      content = .user(isScript ? "````\n\(words)\n````" : guestWords?["text"]?.string ?? words, attachments: (json["attachments"]?.array ?? []).map {
        Attachment(
          id: $0["id"]?.string ?? "", name: $0["name"]?.string ?? "Attachment", mimeType: $0["mimeType"]?.string ?? "",
          isImage: $0["type"]?.string == "image", bytes: $0["fullSizeBytes"]?.int ?? $0["sizeBytes"]?.int)
      })
    case "assistant_message": content = .assistant(text)
    case "reasoning": content = .reasoning(text)
    case "command_execution":
      content = .command(Self.unwrapShell(json["input"]?.string ?? ""), output: json["output"]?.string, exitCode: json["exitCode"]?.int)
    case "file_change":
      let changes = (json["changes"]?.array ?? []).compactMap { $0["path"]?.string }
      let paths = changes.isEmpty ? [json["fileName"]?.string ?? "a file"] : changes
      content = .fileChange(paths.map {
        File(path: $0, added: paths.count == 1 ? json["additions"]?.int ?? 0 : 0, removed: paths.count == 1 ? json["deletions"]?.int ?? 0 : 0)
      })
    case "file_search": content = .search(json["pattern"]?.string ?? "files")
    case "web_search": content = .search((json["patterns"]?.array ?? []).compactMap(\.string).joined(separator: ", "))
    case "dynamic_tool":
      content = .tool(json["toolName"]?.string ?? "Tool", detail: Self.toolDetail(json["input"]))
      if let output = json["output"], output["isError"]?.bool != true, output["htmlRender"] != nil || output["t3McpApp"] != nil { visual = output }
      if status == "completed", let output = json["output"], output["isError"]?.bool != true, let said = output["sentMessage"]?.string, !said.allSatisfy(\.isWhitespace) {
        content = .assistant(said)
        work = nil
        isShownMidway = true
      }
    case "todo_list":
      content = .steps((json["steps"]?.array ?? []).map {
        Step(text: $0["text"]?.string ?? "", state: $0["status"]?.string.flatMap(Step.State.init) ?? .pending)
      })
    case "proposed_plan": content = .plan(json["markdown"]?.string ?? "")
    case "approval_request": content = .approval(requestId: json["requestId"]?.string ?? "")
    case "user_input_request": content = .question(requestId: json["requestId"]?.string ?? "")
    case "secret_request":
      let label = json["label"]?.string ?? "a secret"
      content = switch json["secretStatus"]?.string {
      case "saved": .notice("You gave the agent \(label)")
      case "declined": .notice("You declined to give \(label)")
      case "cancelled": .notice("The request for \(label) was cancelled")
      default: .secret
      }
    case "checkpoint":
      content = .checkpoint((json["files"]?.array ?? []).map {
        File(path: $0["path"]?.string ?? "", added: $0["additions"]?.int ?? 0, removed: $0["deletions"]?.int ?? 0)
      })
    case "subagent": content = .subagent(json["title"]?.string ?? json["prompt"]?.string ?? "", threadId: json["childThreadId"]?.string)
    case "error": content = .error(json["failure"]?["message"]?.string ?? "Something went wrong.")
    case "system_notice", "run_interrupt_result":
      content = .notice(json["message"]?.string ?? "")
      (signInServer, signInThread) = (json["mcpSignIn"]?["server"]?.string, json["providerThreadId"]?.string)
    case "run_interrupt_request":
      // Shown with what came of it.
      stopRequest = StopRequest(by: Related(json["stoppedBy"]), unresponsiveSince: json["unresponsiveAt"]?.date)
      content = .notice("")
    case "thread_created": content = .notice(json["title"]?.string.map { "Created thread · \($0)" } ?? "Created a thread")
    case "link_request", "feedback_request":
      content = Self.outcome(json, type: type, isLocal: isLocal).map(Content.notice) ?? (type == "link_request" ? .linkRequest : .feedbackRequest)
      if [.linkRequest, .feedbackRequest].contains(content) { request = json }
    case "notification": content = .notice(json["summary"]?.string ?? "Notification")
    case "compaction": content = .notice(Self.compaction(json, status: status))
    case "handoff": content = .notice("Context handoff")
    case "handoff_request":
      let answer: String? = switch json["handoffStatus"]?.string {
      case "accepted": json["acceptedLabel"]?.string.map { "Accepted for \($0)" } ?? "Accepted"
      case "declined": "Declined"
      case "cancelled": "Closed"
      default: isLocal ? nil : "Waiting in the original thread"
      }
      content = answer.map { .notice("Move this thread · \($0)") } ?? .moveRequest
    case "fork": content = .notice("Forked from another conversation")
    default: content = .unknown(type)
    }
  }

  /// The name in the script's `meta`, or else what it says it does.
  static func workflowName(_ script: String) -> String {
    for key in ["name", "description"] {
      if let match = try? Regex("\\b\(key):\\s*(['\"`])(.+?)\\1").firstMatch(in: script.prefix(4_000)), let name = match.output[2].substring { return String(name) }
    }
    return "Workflow"
  }

  /// Agents run commands as `/bin/zsh -lc "…"`; people want to read the inner command.
  static func unwrapShell(_ command: String) -> String {
    guard let match = command.wholeMatch(of: /(?:\/\S+\/)?(?:ba|z)?sh -l?c (['"])(.*)\1/.dotMatchesNewlines()) else { return command }
    let inner = String(match.2)
    return match.1 == "\"" ? inner.replacing("\\\"", with: "\"").replacing("\\\\", with: "\\") : inner
  }

  /// "Context compacted (372K → 25.8K tokens)".
  private static func compaction(_ json: JSON, status: String) -> String {
    switch status {
    case "failed":
      let reason = json["summary"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return "Context compaction failed" + (reason.isEmpty ? "" : " · \(reason)")
    case "cancelled", "interrupted": return "Context compaction stopped"
    case "running", "pending": return "Compacting context…"
    default:
      guard let before = json["beforeTokenCount"]?.number, let after = json["afterTokenCount"]?.number else { return "Context compacted" }
      return "Context compacted (\(Tokens.short(before)) → \(Tokens.short(after)) tokens)"
    }
  }

  /// The most telling argument of a tool call, for its one-line row.
  static func toolDetail(_ input: JSON?) -> String? {
    guard let fields = input?.object else { return input?.string }
    for key in ["description", "file_path", "path", "pattern", "query", "url", "command", "prompt", "title"] {
      if let text = fields[key]?.string, !text.isEmpty { return text }
    }
    return nil
  }

  /// Appends streamed text. False when it does not continue exactly what is already here.
  mutating func append(_ chunk: String, at offset: Int, done: Bool, date: Date?) -> Bool {
    guard isStreaming, status == "running" else { return false }
    func join(_ text: String) -> String? { text.utf16.count == offset ? text + chunk : nil }
    switch content {
    case .assistant(let text): guard let next = join(text) else { return false }; content = .assistant(next)
    case .reasoning(let text): guard let next = join(text) else { return false }; content = .reasoning(next)
    case .plan(let text): guard let next = join(text) else { return false }; content = .plan(next)
    default: return false
    }
    if done { isStreaming = false; status = "completed"; completedAt = date ?? completedAt }
    return true
  }
}

/// One turn of the agent.
public struct Run: Identifiable, Equatable, Sendable {
  public let id: String
  public var ordinal: Double
  public var status: String
  public var startedAt: Date?
  public var completedAt: Date?
  var agentId: String?

  public var isActive: Bool { ["preparing", "queued", "starting", "running", "waiting"].contains(status) }
  public var isQueued: Bool { status == "queued" }
  /// Its message never reached the agent: it still waits, or was cancelled first. A run that had
  /// started did deliver it, even when it was cancelled later.
  var holdsMessage: Bool { isQueued || (status == "cancelled" && !hasStarted) }
  private var hasStarted: Bool
  var messageId: String?
  var queuePosition: Double?

  init?(_ json: JSON) {
    guard let id = json["id"]?.string else { return nil }
    self.id = id
    ordinal = json["ordinal"]?.number ?? 0
    status = json["status"]?.string ?? ""
    agentId = json["providerInstanceId"]?.string
    messageId = json["userMessageId"]?.string
    queuePosition = json["queuePosition"]?.number
    hasStarted = json["startedAt"]?.date != nil
    startedAt = json["startedAt"]?.date ?? json["requestedAt"]?.date
    completedAt = json["completedAt"]?.date
  }
}

/// Something the agent waits for a person to answer.
public struct PendingRequest: Identifiable, Equatable, Sendable {
  public struct Question: Identifiable, Equatable, Sendable {
    public struct Option: Identifiable, Equatable, Sendable {
      public var label: String
      public var detail: String
      public var value: String
      /// What it would look like, in Markdown.
      public var preview: String?
      public var id: String { value }
    }
    public let id: String
    public var header: String
    public var text: String
    public var options: [Option]
    public var allowsSeveral: Bool
    /// How many answers it takes when several are allowed. T3 0.1.19 also says how many at most.
    public var fewest = 1
    public var most = Int.max
    public var allowsOther: Bool
    /// Words that stand in the answer from the start.
    public var beginning = ""
    /// It can be passed over.
    public var isOptional = false
  }

  public struct Approval: Equatable, Sendable {
    public var kind: String
    public var prompt: String
    public var folder: String?
    public var reason: String?
    public var appName: String?
    /// Why the agent asks although it has full access.
    public var override: String?
    public var hooks: [Hook]
    public var decisions: [Decision]
  }

  /// A line about the push that a repository's hooks are asked to run for.
  public struct Hook: Equatable, Sendable {
    public var label: String
    public var name: String?
    public var code: String
  }

  /// How an answer reaches the agent.
  public enum Reach: Equatable, Sendable {
    case live
    /// The agent is gone, and the answer goes to it as a message.
    case message
    /// Nothing waits for the answer any more.
    case none
  }

  public enum Kind: Equatable, Sendable {
    case approval(Approval)
    case questions([Question])
  }

  public struct Decision: Identifiable, Equatable, Sendable {
    public let id: String
    public var label: String
    /// What to know before choosing it.
    public var warning: String?
  }

  public let id: String
  public var kind: Kind
  public var reach = Reach.live
  /// A question that can be put aside without an answer.
  public var canDismiss = false
}

/// One open thread, kept current by `orchestration.subscribeThread`.
public struct ThreadDetail: Sendable {
  public static let method = "orchestration.subscribeThread"
  public static func request(_ threadId: String) -> JSON {
    [
      "threadId": .string(threadId), "requestCompletionMarker": true, "acceptBoundedSnapshot": true,
      "acceptTextDeltas": true,
    ]
  }

  public enum Outcome: Equatable, Sendable {
    case applied
    /// The stream no longer lines up with what is here: subscribe again.
    case outOfStep
  }

  public private(set) var entries: [Entry] = []
  public private(set) var runs: [String: Run] = [:]
  public private(set) var isLoaded = false
  public private(set) var isDeleted = false
  /// Set while older entries exist on the server.
  public private(set) var olderCursor: String?
  private var checkpoints: [Checkpoint] = []
  /// Scopes of other repositories in the project; the thread itself goes back by its own.
  private var repositoryScopes: Set<String> = []
  private var requests: [String: (status: String, createdAt: String, reach: PendingRequest.Reach)] = [:]
  private var requestItems: [String: JSON] = [:]
  /// How much the agent had in mind when it last said so, and how long that stays cheap to read again.
  public internal(set) var memory: Memory?
  /// The agents that can't go on with a turn that was cut short.
  var forgetful: Set<String> = []
  /// What people wrote, by message id. A waiting message has no entry yet, only this.
  private var written: [String: String] = [:]
  private var sequence = -1.0
  private var newestAtSnapshot = -1.0

  public init() {}

  public mutating func apply(_ item: JSON) -> Outcome {
    switch item["kind"]?.string {
    case "snapshot": load(item)
    case "event":
      guard advance(item) else { return .applied }
      if let event = item["event"] { apply(event: event["type"]?.string ?? "", event["payload"] ?? .null) }
    case "text-delta":
      guard advance(item) else { return .applied }
      return apply(delta: item)
    default: break
    }
    return .applied
  }

  private mutating func advance(_ item: JSON) -> Bool {
    guard let next = item["sequence"]?.number, next > sequence else { return false }
    sequence = next
    return true
  }

  private mutating func load(_ item: JSON) {
    let projection = item["projection"] ?? .null
    entries = (projection["visibleTurnItems"]?.array ?? []).compactMap(Self.entry)
    runs = Dictionary((projection["runs"]?.array ?? []).compactMap(Run.init).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    requests = [:]
    requestItems = [:]
    written = [:]
    for message in projection["messages"]?.array ?? [] { track(message: message) }
    for request in projection["runtimeRequests"]?.array ?? [] { track(request) }
    for key in ["turnItems", "visibleTurnItems"] {
      for row in projection[key]?.array ?? [] { track(requestItem: row["item"] ?? row) }
    }
    memory = nil
    for turn in projection["providerTurns"]?.array ?? [] { track(memory: turn) }
    forgetful = Set((projection["providerSessions"]?.array ?? []).filter { $0["capabilities"]?["turns"]?["supportsNativeResume"]?.bool == false }.compactMap { $0["providerInstanceId"]?.string })
    checkpoints = (projection["checkpoints"]?.array ?? []).compactMap(Checkpoint.init)
    repositoryScopes = []
    for scope in projection["checkpointScopes"]?.array ?? [] { track(scope: scope) }
    olderCursor = item["hasMoreHistory"]?.bool == true ? item["historyCursor"]?.string : nil
    newestAtSnapshot = item["latestLocalTurnOrdinal"]?.number ?? -1
    sequence = item["snapshotSequence"]?.number ?? 0
    isLoaded = true
  }

  fileprivate static func entry(_ row: JSON) -> Entry? {
    row["item"].flatMap { Entry($0, isLocal: row["visibility"]?.string == "local") }
  }

  private mutating func apply(event type: String, _ payload: JSON) {
    switch type {
    case "turn-item.updated":
      track(requestItem: payload)
      if let entry = Entry(payload) { upsert(entry) }
    case "run.created", "run.updated": if let run = Run(payload) { runs[run.id] = run }
    case "runtime-request.updated": track(payload)
    case "provider-turn.updated": track(memory: payload)
    case "message.updated": track(message: payload)
    case "checkpoint-scope.created": track(scope: payload)
    case "checkpoint.captured":
      if let checkpoint = Checkpoint(payload) {
        checkpoints.removeAll { $0.id == checkpoint.id }
        checkpoints.append(checkpoint)
      }
    case "thread.deleted": isDeleted = true
    default: break
    }
  }

  private mutating func upsert(_ entry: Entry) {
    if let index = entries.lastIndex(where: { $0.id == entry.id }) {
      if entries[index].ordinal == entry.ordinal { entries[index] = entry; return }
      entries.remove(at: index)
    } else if olderCursor != nil, entry.ordinal <= newestAtSnapshot, entry.runId.flatMap({ runs[$0] })?.isActive != true {
      // An update to an entry above the loaded window arrives with the older page. A late entry
      // between loaded ones of the same turn belongs here.
      guard let runId = entry.runId, entries.contains(where: { $0.isLocal && $0.runId == runId && $0.ordinal <= entry.ordinal })
      else { return }
    }
    // Inherited rows come first and have ordinals of their own, so only local rows are compared.
    let index = entries.lastIndex { !$0.isLocal || ($0.ordinal, $0.id) < (entry.ordinal, entry.id) }
    entries.insert(entry, at: index.map { $0 + 1 } ?? 0)
  }

  private mutating func apply(delta: JSON) -> Outcome {
    // A message delta names the row that mirrors it; other deltas name the row itself.
    let target = delta["target"]?.string == "turn-item" ? delta["id"]?.string : delta["mirrorItemId"]?.string
    guard let target else { return .applied }
    guard let index = entries.lastIndex(where: { $0.id == target }) else { return .outOfStep }
    let continues = entries[index].append(delta["chunk"]?.string ?? "", at: delta["offset"]?.int ?? 0, done: delta["done"]?.bool == true, date: delta["updatedAt"]?.date)
    return continues ? .applied : .outOfStep
  }

  private mutating func track(message: JSON) {
    guard message["role"]?.string == "user", let id = message["id"]?.string else { return }
    written[id] = message["text"]?.string ?? ""
  }

  private mutating func track(scope: JSON) {
    if let id = scope["id"]?.string, scope["repositoryPath"]?.string != nil { repositoryScopes.insert(id) }
  }

  // MARK: Going back

  /// A point the thread can go back to.
  public struct Checkpoint: Equatable, Sendable {
    public let id: String
    public let scopeId: String
    var isStale: Bool
    var isReady: Bool
    var isConversationOnly: Bool
    /// The turn it was taken after. Missing for the state before the first one.
    var turn: Int?
    var place: Int
    /// Files can go back too, not just the conversation.
    public var restoresFiles: Bool { isReady && !isConversationOnly }

    init?(_ json: JSON) {
      guard let id = json["id"]?.string, let scope = json["scopeId"]?.string else { return nil }
      self.id = id
      scopeId = scope
      isStale = json["status"]?.string == "stale"
      isReady = json["status"]?.string == "ready"
      isConversationOnly = json["conversationOnly"]?.bool == true
      turn = json["appRunOrdinal"]?.int
      place = json["ordinalWithinScope"]?.int ?? 0
    }
  }

  /// Where the thread was just before a message, so it can be written again. Nil when it can't go there.
  public func checkpoint(before entry: Entry) -> Checkpoint? {
    guard entry.isLocal, entry.startsTurn, activeRun == nil, let run = entry.runId.flatMap({ runs[$0] }) else { return nil }
    let earlier = runs.values.filter { $0.ordinal < run.ordinal && $0.status != "rolled_back" && !$0.holdsMessage }.max { $0.ordinal < $1.ordinal }
    let turn = earlier.map { Int($0.ordinal) } ?? 0
    // Turns before the loaded part exist but aren't here, so an unknown first one is not the start.
    if turn == 0, olderCursor != nil { return nil }
    return checkpoints.last {
      !repositoryScopes.contains($0.scopeId) && !$0.isStale
        && ($0.turn == turn || ($0.turn == nil && $0.place == turn && (turn == 0 || $0.isConversationOnly)))
    }
  }

  /// The thread went back to before this message.
  public func hasLeft(_ entry: Entry) -> Bool { entry.runId.flatMap { runs[$0] }.map { $0.status == "rolled_back" } ?? !entries.contains { $0.id == entry.id } }

  /// The last turn, when it was cut short and can go on from there.
  public var resumableRun: Run? {
    guard let last = runs.values.filter({ !$0.holdsMessage && $0.status != "rolled_back" }).max(by: { $0.ordinal < $1.ordinal }) else { return nil }
    if last.status == "interrupted" { return last }
    return last.status == "failed" && entries.contains { $0.runId == last.id && $0.isLimit } ? last : nil
  }

  // MARK: Requests

  private mutating func track(_ request: JSON) {
    guard let id = request["id"]?.string else { return }
    let reach: PendingRequest.Reach = switch request["responseCapability"]?["type"]?.string { case "message": .message; case "not_resumable": .none; default: .live }
    requests[id] = (request["status"]?.string ?? "", request["createdAt"]?.string ?? "", reach)
  }

  private mutating func track(requestItem item: JSON) {
    guard let id = item["requestId"]?.string else { return }
    requestItems[id] = item
  }

  /// What the agent waits for, oldest first.
  public var pending: [PendingRequest] {
    requests.filter { $0.value.status == "pending" }.sorted { $0.value.createdAt < $1.value.createdAt }.compactMap { id, state in
      guard let item = requestItems[id] else { return nil }
      switch item["type"]?.string {
      case "approval_request":
        let offered = (item["options"]?.array ?? []).compactMap { option in
          option["decision"]?.string.map {
            PendingRequest.Decision(
              id: $0, label: option["scope"]?.string == "project" ? "Always Allow in This Project" : option["label"]?.string ?? $0, warning: option["warning"]?.string)
          }
        }
        let fallback = [
          PendingRequest.Decision(id: "cancel", label: "Cancel"),
          PendingRequest.Decision(id: "decline", label: "Decline"),
          PendingRequest.Decision(id: "acceptForSession", label: "Always Allow This Session"),
          PendingRequest.Decision(id: "accept", label: "Approve"),
        ]
        let (prompt, folder) = Self.prompt(item["prompt"]?.string ?? "")
        return PendingRequest(
          id: id,
          kind: .approval(.init(
            kind: item["requestKind"]?.string ?? "", prompt: prompt, folder: folder, reason: item["reason"]?.string, appName: item["appName"]?.string,
            override: item["fullAccessOverride"]?.string, hooks: Self.hooks(item["pushHooks"]), decisions: offered.isEmpty ? fallback : offered)),
          reach: state.reach)
      case "user_input_request":
        return PendingRequest(id: id, kind: .questions((item["questions"]?.array ?? []).compactMap(Self.question)), reach: state.reach,
          canDismiss: state.reach == .message || item["responseMode"]?.string == "message")
      default: return nil
      }
    }
  }

  private static func hooks(_ json: JSON?) -> [PendingRequest.Hook] {
    guard let json else { return [] }
    return [.init(label: "Branch", code: json["branch"]?.string ?? "")]
      + (json["files"]?.array ?? []).compactMap { $0.string.map { .init(label: "Hook file", code: $0) } }
      + (json["commands"]?.array ?? []).map { .init(label: "Configured hook", name: $0["name"]?.string, code: $0["command"]?.string ?? "") }
  }

  /// Codex writes the command, then a `cwd …` line and sometimes a `network …` line. The folder is
  /// shown on its own: the same command means something else in another folder.
  static func prompt(_ text: String) -> (String, folder: String?) {
    var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let network = lines.count > 1 && lines.last?.hasPrefix("network ") == true ? lines.removeLast() : nil
    let folder = lines.count > 1 && lines.last?.hasPrefix("cwd ") == true ? String(lines.removeLast().dropFirst(4)) : nil
    return ([Entry.unwrapShell(lines.joined(separator: "\n")), network].compactMap { $0 }.joined(separator: "\n"), folder)
  }

  private static func question(_ json: JSON) -> PendingRequest.Question? {
    guard let id = json["id"]?.string else { return nil }
    let fewest = max(1, json["minSelections"]?.int ?? 1)
    return .init(
      id: id, header: json["header"]?.string ?? "", text: json["question"]?.string ?? "",
      options: (json["options"]?.array ?? []).compactMap { option in
        option["label"]?.string.map { .init(label: $0, detail: option["description"]?.string ?? "", value: option["value"]?.string ?? $0, preview: option["preview"]?.string) }
      },
      allowsSeveral: json["multiSelect"]?.bool ?? false, fewest: fewest,
      most: max(fewest, json["maxSelections"]?.int ?? .max), allowsOther: json["allowCustomAnswer"]?.bool ?? true,
      beginning: json["initialAnswer"]?.string ?? "", isOptional: json["required"]?.bool == false)
  }

  // MARK: History

  /// Adds an older page. It can overlap what is here: new rows go just before the next row both have.
  public mutating func add(_ page: HistoryPage) {
    let known = Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { $1 })
    var merged: [Entry] = []
    var fresh: [Entry] = []
    var next = 0
    for row in page.entries {
      guard let index = known[row.id] else { fresh.append(row); continue }
      guard index >= next else { continue }
      merged += entries[next..<index]
      merged += fresh
      merged.append(entries[index])
      fresh = []
      next = index + 1
    }
    entries = merged + fresh + entries[next...]
    olderCursor = page.olderCursor
  }

  // MARK: Reading

  public var activeRun: Run? { runs.values.filter { $0.isActive && !$0.isQueued }.max { $0.ordinal < $1.ordinal } }

  /// Rows to draw. Turns that were rolled back and messages the agent has not received stay out.
  public var visibleEntries: [Entry] {
    entries.filter { entry in
      guard entry.isLocal, let run = entry.runId.flatMap({ runs[$0] }) else { return true }
      return run.status != "rolled_back" && !(entry.isQueued && run.holdsMessage)
    }
  }

  /// A message that waits for the running turn to end. Its id is the id of the run it will start.
  public struct Waiting: Identifiable, Equatable, Sendable {
    public let id: String
    public var text: String
  }

  public var queued: [Waiting] {
    runs.values.filter(\.isQueued).sorted { ($0.queuePosition ?? $0.ordinal, $0.ordinal) < ($1.queuePosition ?? $1.ordinal, $1.ordinal) }
      .compactMap { run in run.messageId.flatMap { written[$0] }.map { Waiting(id: run.id, text: $0) } }
  }
}

/// Entries from before the part of a thread that is loaded.
public struct HistoryPage: Sendable {
  public var entries: [Entry]
  public var olderCursor: String?

  init(_ json: JSON) {
    entries = (json["items"]?.array ?? []).compactMap(ThreadDetail.entry)
    olderCursor = json["hasMoreHistory"]?.bool == true ? json["nextCursor"]?.string : nil
  }
}
