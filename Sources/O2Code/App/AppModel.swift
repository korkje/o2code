import AppKit
import Observation
import T3Kit

/// What the main area shows.
enum Destination: Hashable {
  case thread(String)
  case newThread(projectId: String?)
  case notBuilt(Feature)
}

/// The connection to one T3 server and everything the sidebar needs from it.
@Observable final class AppModel {
  enum Status: Equatable {
    case unpaired
    case connecting
    case online
    /// Trying again by itself.
    case offline(String)
  }

  private(set) var status = Status.unpaired
  private(set) var shell = Shell()
  private(set) var agents: [Agent] = []
  private(set) var serverName = "This Mac"
  /// Editors installed on the server's machine, in the server's order.
  private(set) var editors: [String] = []
  private(set) var git: GitStatus?
  /// A failed action, shown once in an alert.
  var problem: String?

  var destination: Destination? { didSet { if destination != oldValue { destinationChanged() } } }
  private(set) var openThread: ThreadModel?
  private var isVisiting = false
  /// Recently opened threads, so going back to one shows it at once while it refreshes.
  private var recentThreads: [ThreadModel] = []
  private var drafts: [String: String] = [:]

  var showsDetails = true
  var showsTerminal = false
  var showsInspector = false
  /// What the inspector shows.
  enum Inspected: Hashable {
    case branch
    case turn(threadId: String, Int)
    case notBuilt(Feature)
  }
  private(set) var inspected = Inspected.branch
  var search = ""
  /// Shows one project's threads only.
  var projectFilter: String?
  var showsSettled = false
  var showsSnoozed = false

  private let store: SessionStore
  private(set) var connection: Connection?
  private var loop: Task<Void, Never>?

  init(store: SessionStore) { self.store = store }

  // MARK: Pairing and connection

  func start() {
    guard let session = store.load() else { return status = .unpaired }
    connect(session)
  }

  func pair(link: String) async throws {
    let session = try await Pairing.pair(link: link, clientName: "o2code on \(Host.current().localizedName ?? "Mac")")
    try store.save(session)
    connect(session)
  }

  func unpair() {
    loop?.cancel()
    connection?.close()
    connection = nil
    store.clear()
    shell = Shell()
    agents = []
    destination = nil
    recentThreads = []
    status = .unpaired
  }

  private func connect(_ session: Session) {
    loop?.cancel()
    connection?.close()
    status = .connecting
    loop = Task { [weak self] in
      var delay = 0.5
      while !Task.isCancelled {
        let connection = Connection(session: session)
        connection.open()
        guard let self else { return connection.close() }
        self.connection = connection
        self.openThread?.attach(connection)
        let config = Task { try? await self.followConfig(connection) }
        do {
          // The shell of a lost connection stays on screen; its successor starts from a new snapshot.
          var shell = Shell()
          try await connection.stream(Shell.method, Shell.request) { items in
            for item in items { shell.apply(item) }
            guard shell.isLoaded else { return }
            self.shell = shell
            self.status = .online
            self.visitOpenThread()
            delay = 0.5
          }
        } catch {
          if !Task.isCancelled { self.status = .offline(error.localizedDescription) }
        }
        if !Task.isCancelled, self.status == .online { self.status = .offline("The server ended the connection.") }
        config.cancel()
        connection.close()
        if Task.isCancelled { return }
        try? await Task.sleep(for: .seconds(delay))
        delay = min(delay * 2, 10)
      }
    }
  }

  private func followConfig(_ connection: Connection) async throws {
    try await connection.stream("subscribeServerConfig", ["omitKeybindings": true]) { events in
      for event in events {
        if let config = event["config"] {
          agents = Agent.list(config["providers"])
          editors = (config["availableEditors"]?.array ?? []).compactMap(\.string)
          serverName = config["environment"]?["label"]?.string ?? serverName
        } else if let providers = event["payload"]?["providers"] {
          agents = Agent.list(providers)
        }
      }
    }
  }

  // MARK: Navigation

  private func destinationChanged() {
    guard case .thread(let id) = destination else {
      openThread?.detach()
      openThread = nil
      return
    }
    guard openThread?.id != id else { return }
    openThread?.detach()
    let model = recentThreads.first { $0.id == id } ?? ThreadModel(id: id)
    recentThreads.removeAll { $0.id == id }
    recentThreads = [model] + recentThreads.prefix(7)
    openThread = model
    if let connection { model.attach(connection) }
    visitOpenThread()
  }

  /// Marks the open thread as read once a person can see it.
  func visitOpenThread() {
    guard let id = openThread?.id, shell.threads[id]?.isUnread == true, !isVisiting, NSApp.isActive || Studio.isRunning else { return }
    isVisiting = true
    Task {
      await perform(.visit(threadId: id))
      isVisiting = false
    }
  }

  func newThread() {
    var projectId: String?
    if case .thread(let id) = destination { projectId = shell.threads[id]?.projectId }
    destination = .newThread(projectId: projectId ?? shell.projects.first { !$0.isArchived }?.id)
  }

  func showDiff(_ inspected: Inspected) {
    self.inspected = inspected
    showsInspector = true
  }

  func showNotBuilt(_ feature: Feature) { showDiff(.notBuilt(feature)) }

  // MARK: The open thread's folder

  /// The checkout the open thread or the new thread's project works in.
  var folder: String? {
    switch destination {
    case .thread: selectedThread.flatMap { $0.worktree ?? project($0.projectId)?.path }
    case .newThread(let projectId): project(projectId)?.path
    default: nil
    }
  }

  func followGit(in folder: String) async {
    git = nil
    try? await connection?.stream(GitStatus.method, GitStatus.request(folder: folder)) { events in
      for event in events where event["local"] != nil { git = GitStatus(event: event) }
    }
  }

  func diff(_ inspected: Inspected) async throws -> Diff {
    guard let connection else { return Diff("") }
    switch inspected {
    case .branch:
      guard let folder else { return Diff("") }
      return try await connection.branchDiff(folder: folder)
    case .turn(let threadId, let turn): return try await connection.turnDiff(threadId: threadId, turn: turn)
    case .notBuilt: return Diff("")
    }
  }

  func open(_ path: String, in editor: String, line: Int? = nil) {
    Task {
      do { try await connection?.open(path, in: editor, line: line) } catch { problem = error.localizedDescription }
    }
  }

  /// Web links go to the browser. Anything else an agent links to is a file on the server's machine.
  func open(link: URL) {
    if let scheme = link.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
      NSWorkspace.shared.open(link)
      return
    }
    guard link.scheme == nil || link.isFileURL, let editor = editors.first else { return NSSound.beep() }
    // Agents write `path/file.swift:12` or `path/file.swift#L12`.
    var path = link.path(percentEncoded: false)
    var line = link.fragment.flatMap { Int($0.trimmingPrefix("L").prefix { $0.isNumber }) }
    if let match = path.firstMatch(of: /:(\d+)(?::\d+)?$/) {
      line = Int(match.1)
      path.removeSubrange(match.range)
    }
    if !path.hasPrefix("/") { path = (folder ?? "") + "/" + path }
    open(path, in: editor, line: line)
  }

  // MARK: Reading

  func project(_ id: String?) -> Project? { shell.projects.first { $0.id == id } }
  func agent(_ id: String?) -> Agent? { agents.first { $0.id == id } }
  var selectedThread: ThreadSummary? { if case .thread(let id) = destination { shell.threads[id] } else { nil } }

  func shelves(now: Date) -> ThreadShelves {
    let threads = shell.listed.filter { projectFilter == nil || $0.projectId == projectFilter }
    guard !search.isEmpty else { return ThreadShelves(threads, now: now) }
    return ThreadShelves(
      threads.filter {
        $0.title.localizedStandardContains(search) || ($0.branch ?? "").localizedStandardContains(search)
          || (project($0.projectId)?.title ?? "").localizedStandardContains(search)
      }, now: now)
  }

  /// What a new thread starts with: the project's own choice, else what was used last there or anywhere.
  func defaultModel(projectId: String?) -> ModelChoice? {
    if let choice = project(projectId)?.defaultModel, agent(choice.agentId)?.isReady == true { return choice }
    let recent = shell.threads.values.sorted { $0.lastMessageAt > $1.lastMessageAt }.filter { agent($0.model?.agentId)?.isReady == true }
    if let choice = (recent.first { $0.projectId == projectId } ?? recent.first)?.model { return choice }
    guard let agent = agents.first(where: { $0.isReady && !$0.models.isEmpty }) else { return nil }
    return ModelChoice(agentId: agent.id, model: (agent.models.first(where: \.isDefault) ?? agent.models[0]).id)
  }

  /// The threads in the order the sidebar shows them.
  private var visibleOrder: [ThreadSummary] {
    let shelves = shelves(now: .now)
    return shelves.pinned + shelves.active + (showsSnoozed ? shelves.snoozed : []) + (showsSettled ? shelves.settled : [])
  }

  func step(_ offset: Int) {
    let order = visibleOrder
    guard !order.isEmpty else { return }
    let current = order.firstIndex { $0.id == selectedThread?.id }
    let next = current.map { min(max($0 + offset, 0), order.count - 1) } ?? 0
    destination = .thread(order[next].id)
  }

  // MARK: Drafts and settings of what is open

  /// Drafts belong to a thread, or to the project a new thread is for.
  private var draftKey: String {
    switch destination {
    case .thread(let id): id
    case .newThread: "new"
    default: ""
    }
  }

  var draft: String {
    get { drafts[draftKey] ?? "" }
    set { drafts[draftKey] = newValue }
  }

  /// How the next thread starts. An open thread keeps these on the server instead.
  struct Setup {
    var model: ModelChoice?
    var mode = RuntimeMode.fullAccess
    var isPlanning = false
    var inNewWorktree = false
  }
  private var setup = Setup()

  var choice: ModelChoice? {
    get {
      if let thread = selectedThread { return thread.model }
      if case .newThread(let projectId) = destination { return setup.model ?? defaultModel(projectId: projectId) }
      return nil
    }
    set {
      guard let newValue else { return }
      if let thread = selectedThread { run(.setModel(threadId: thread.id, newValue)) } else { setup.model = newValue }
    }
  }

  var mode: RuntimeMode {
    get { selectedThread?.mode ?? setup.mode }
    set { if let thread = selectedThread { run(.setMode(threadId: thread.id, newValue)) } else { setup.mode = newValue } }
  }

  var isPlanning: Bool {
    get { selectedThread?.isPlanning ?? setup.isPlanning }
    set { if let thread = selectedThread { run(.setPlanning(threadId: thread.id, newValue)) } else { setup.isPlanning = newValue } }
  }

  var inNewWorktree: Bool {
    get { setup.inNewWorktree }
    set { setup.inNewWorktree = newValue }
  }

  // MARK: Changing

  private(set) var isSending = false

  var canSend: Bool {
    guard status == .online, !isSending, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    if case .newThread(let projectId) = destination { return projectId != nil && choice != nil }
    return selectedThread != nil
  }

  /// Sends the draft. It stays in the box when the server does not take it.
  func send(_ delivery: Command.Delivery = .auto) async {
    guard canSend else { return }
    let (key, text) = (draftKey, draft)
    isSending = true
    defer { isSending = false }
    var sent = false
    if case .newThread(let projectId?) = destination, let choice {
      sent = await launch(
        projectId: projectId, text: text, model: choice, mode: setup.mode, isPlanning: setup.isPlanning,
        inNewWorktree: setup.inNewWorktree)
      if sent { setup = Setup(mode: setup.mode) }
    } else if let thread = selectedThread {
      sent = await perform(.send(threadId: thread.id, text: text, delivery: delivery))
    }
    if sent, drafts[key] == text { drafts[key] = nil }
  }

  func stop() { if let id = openThread?.id { run(.stop(threadId: id)) } }

  func togglePin() {
    guard let thread = selectedThread else { return }
    run(thread.pinnedAt == nil ? .pin(threadId: thread.id) : .unpin(threadId: thread.id))
  }

  func toggleSettled() {
    guard let thread = selectedThread else { return }
    run(thread.isSettled ? .unsettle(threadId: thread.id) : .settle(threadId: thread.id))
  }

  func addProject(at url: URL) async {
    await deliver(Command.addProject(title: url.lastPathComponent, path: url.path(percentEncoded: false)))
  }

  func run(_ command: Command) { Task { await perform(command) } }

  @discardableResult func perform(_ command: Command) async -> Bool { await deliver(command.request()) != nil }

  /// Sends a change and returns the answer, or shows what went wrong. A connection lost on the way
  /// leaves it unknown whether the server got the request, so the same one goes out again on the next.
  @discardableResult private func deliver(_ request: Command.Request) async -> JSON? {
    var used: Connection?
    for attempt in 0..<3 {
      guard let connection = await freshConnection(after: used) else { break }
      used = connection
      do {
        return try await connection.run(request)
      } catch ConnectionError.closed where attempt < 2 {
        continue
      } catch is CancellationError {
        return nil
      } catch {
        problem = error.localizedDescription
        return nil
      }
    }
    problem = "Not connected to T3 right now. Nothing was changed as far as o2code knows."
    return nil
  }

  /// The current connection once it is online, waiting a little for a new one when it was lost.
  private func freshConnection(after used: Connection?) async -> Connection? {
    for _ in 0..<60 {
      if status == .online, let connection, connection !== used { return connection }
      guard status != .unpaired, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return nil }
    }
    return nil
  }

  private func launch(projectId: String, text: String, model: ModelChoice, mode: RuntimeMode, isPlanning: Bool, inNewWorktree: Bool) async -> Bool {
    let request = Command.launch(
      projectId: projectId, text: text, model: model, mode: mode, isPlanning: isPlanning, inNewWorktree: inNewWorktree)
    guard let id = await deliver(request)?["threadId"]?.string else { return false }
    destination = .thread(id)
    return true
  }
}
