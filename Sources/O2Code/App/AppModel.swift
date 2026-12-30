import AppKit
import Observation
import T3Kit

/// What the main area shows.
enum Destination: Hashable {
  case thread(Ref)
  case newThread(Ref?)
  case settings
  case notBuilt(Feature)
}

/// Everything the window shows: the servers, what is open, and what the person is writing.
@Observable final class AppModel {
  private(set) var servers: [Server] = []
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
  /// Show the threads of one server or one project only.
  var serverFilter: Server.ID?
  var projectFilter: Ref?
  /// The shelves at the bottom of the sidebar that are unfolded. T3 starts with all of them folded too.
  private(set) var openShelves = Set((UserDefaults.standard.stringArray(forKey: "openShelves") ?? []).compactMap(ThreadSummary.Shelf.init))
  var settledLimit = 10
  /// The thread being dragged in the sidebar.
  private(set) var dragged: Ref?
  private var move: ThreadMove?

  private let store: SessionStore

  init(store: SessionStore) { self.store = store }

  // MARK: Servers

  func start() { for saved in store.load() { add(saved) } }

  func pair(link: String, isThisMac: Bool = false) async throws {
    let session = try await Pairing.pair(link: link, clientName: "o2code on \(Host.current().localizedName ?? "Mac")")
    let base = session.server.base
    let server = add(SavedServer(session: session, name: base.host() ?? "T3", isThisMac: isThisMac || LocalT3.isLoopback(base)))
    try save()
    // The name in the list is right from the start when the server answers at once.
    for _ in 0..<40 where server.environmentId == nil { try? await Task.sleep(for: .milliseconds(50)) }
    if self.server(server.id) !== server { throw AlreadyConnected(name: server.name) }
  }

  struct AlreadyConnected: LocalizedError {
    let name: String
    var errorDescription: String? { "\(name) is already connected." }
  }

  func connectThisMac() async throws { try await pair(link: try await LocalT3.pairingLink(), isThisMac: true) }

  @discardableResult private func add(_ saved: SavedServer) -> Server {
    let server = Server(saved)
    server.onConnection = { [weak self] server in
      if self?.openThread?.id.server == server.id, let connection = server.connection { self?.openThread?.attach(connection) }
    }
    server.onShell = { [weak self] _ in self?.visitOpenThread() }
    server.onIdentity = { [weak self] in self?.identified($0) }
    if let index = servers.firstIndex(where: { $0.id == server.id }) {
      servers[index].close()
      servers[index] = server
    } else {
      servers.append(server)
    }
    server.connect()
    return server
  }

  /// A server knows its own name and identity, so both are learned after connecting.
  private func identified(_ server: Server) {
    // Two addresses can lead to the same server. The older pairing stays unless it stopped working.
    if let twin = servers.first(where: { $0 !== server && $0.environmentId != nil && $0.environmentId == server.environmentId }) {
      let (kept, dropped) = twin.status == .online ? (twin, server) : (server, twin)
      kept.isThisMac = kept.isThisMac || dropped.isThisMac
      remove(dropped)
      return
    }
    try? save()
  }

  func remove(_ server: Server) {
    server.close()
    servers.removeAll { $0 === server }
    recentThreads.removeAll { $0.id.server == server.id }
    if self.server == nil, destination != .settings { destination = nil }
    if serverFilter == server.id { serverFilter = nil }
    if projectFilter?.server == server.id { projectFilter = nil }
    do { try save() } catch { problem = error.localizedDescription }
  }

  private func save() throws { try store.save(servers.map(\.saved)) }

  func server(_ id: Server.ID?) -> Server? { servers.first { $0.id == id } }

  /// The server of what is open.
  var server: Server? {
    switch destination {
    case .thread(let ref): server(ref.server)
    case .newThread(let ref): server(ref?.server)
    default: nil
    }
  }

  // MARK: Navigation

  private func destinationChanged() {
    inspected = .branch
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
    if let connection = server?.connection { model.attach(connection) }
    visitOpenThread()
  }

  /// Marks the open thread as read once a person can see it.
  func visitOpenThread() {
    guard let thread = selectedThread, thread.isUnread, !isVisiting, NSApp.isActive || Studio.isRunning else { return }
    isVisiting = true
    Task {
      await perform(.visit(threadId: thread.id))
      isVisiting = false
    }
  }

  func newThread() {
    destination = .newThread(selectedThread?.projectRef ?? projectFilter ?? projects.first?.ref)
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
    case .thread: selectedThread.flatMap { $0.worktree ?? project($0.projectRef)?.path }
    case .newThread(let project): self.project(project)?.path
    default: nil
    }
  }

  func followGit(in folder: String) async {
    git = nil
    try? await server?.connection?.stream(GitStatus.method, GitStatus.request(folder: folder)) { events in
      for event in events where event["local"] != nil { git = GitStatus(event: event) }
    }
  }

  func diff(_ inspected: Inspected) async throws -> Diff {
    guard let connection = server?.connection else { return Diff("") }
    switch inspected {
    case .branch:
      guard let folder else { return Diff("") }
      return try await connection.branchDiff(folder: folder)
    case .turn(let threadId, let turn): return try await connection.turnDiff(threadId: threadId, turn: turn)
    case .notBuilt: return Diff("")
    }
  }

  func open(_ path: String, in editor: String, line: Int? = nil) {
    let connection = server?.connection
    Task {
      do { try await connection?.open(path, in: editor, line: line) } catch { problem = error.localizedDescription }
    }
  }

  /// Web links go to the browser. Anything else an agent links to is a file on the server's
  /// machine, which only makes sense to open when that is this Mac.
  func open(link: URL) {
    if let scheme = link.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
      NSWorkspace.shared.open(link)
      return
    }
    guard link.scheme == nil || link.isFileURL, let server, server.isThisMac, let editor = server.editors.first else { return NSSound.beep() }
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

  func project(_ ref: Ref?) -> Project? { server(ref?.server)?.project(ref?.id) }
  var selectedThread: ThreadSummary? { if case .thread(let ref) = destination { server(ref.server)?.shell.threads[ref.id] } else { nil } }

  /// Projects of all servers, by name.
  var projects: [Project] {
    servers.flatMap(\.shell.projects).filter { !$0.isArchived }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  func shelves(now: Date) -> ThreadShelves {
    let shelves = shelvesOnServer(now: now)
    return move?.applied(to: shelves) ?? shelves
  }

  private func shelvesOnServer(now: Date) -> ThreadShelves {
    let threads = servers.filter { serverFilter == nil || $0.id == serverFilter }.flatMap(\.shell.listed)
      .filter { projectFilter == nil || $0.projectRef == projectFilter }
    guard !search.isEmpty else { return ThreadShelves(threads, now: now) }
    return ThreadShelves(
      threads.filter {
        $0.title.localizedStandardContains(search) || ($0.branch ?? "").localizedStandardContains(search)
          || (project($0.projectRef)?.title ?? "").localizedStandardContains(search)
      }, now: now)
  }

  /// The threads in the order the sidebar shows them.
  private var visibleOrder: [ThreadSummary] {
    let shelves = shelves(now: .now)
    return shelves.pinned + shelves.active + [.working, .snoozed, .settled].flatMap { rows(of: $0, in: shelves) }
  }

  /// Moves a dragged thread, and shows it in its new place while the servers catch up.
  func drop(_ ref: Ref, on shelf: ThreadSummary.Shelf, at index: Int) {
    guard move == nil, let thread = server(ref.server)?.shell.listed.first(where: { $0.id == ref.id }) else { return }
    let now = Date.now
    let next = ThreadMove(
      thread, to: shelf, at: index, shown: shelves(now: now),
      all: ThreadShelves(servers.flatMap(\.shell.listed), now: now), now: now
    ) { server($0)?.status == .online }
    guard let next else { return }
    move = next
    Task {
      defer { move = nil }
      for step in next.steps {
        guard await perform(step.command, on: server(step.serverId)) else { return }
      }
      // The new order arrives apart from the answers. Without this wait the row could jump back for a moment.
      for _ in 0..<40 {
        let shelves = shelvesOnServer(now: .now)
        if next.applied(to: shelves) == shelves { return }
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
  }

  func toggle(_ shelf: ThreadSummary.Shelf) {
    openShelves.formSymmetricDifference([shelf])
    if !Studio.isRunning { UserDefaults.standard.set(openShelves.map(\.rawValue), forKey: "openShelves") }
  }

  /// What a shelf at the bottom shows. The open thread stays in sight when its shelf is folded.
  func rows(of shelf: ThreadSummary.Shelf, in shelves: ThreadShelves) -> [ThreadSummary] {
    let threads = shelves[shelf]
    if !search.isEmpty { return threads }
    let limit = !openShelves.contains(shelf) ? 0 : shelf == .settled ? settledLimit : threads.count
    return threads.prefix(limit) + threads.dropFirst(limit).filter { $0.ref == selectedThread?.ref }
  }

  /// Called when the list starts a drag. Nothing tells when it ends, so this watches the button.
  func dragStarted(_ ref: Ref) {
    dragged = ref
    Task {
      while NSEvent.pressedMouseButtons & 1 == 1 { try? await Task.sleep(for: .milliseconds(100)) }
      // The drop itself comes right after the release.
      try? await Task.sleep(for: .milliseconds(400))
      if dragged == ref { dragged = nil }
    }
  }

  func step(_ offset: Int) {
    let order = visibleOrder
    guard !order.isEmpty else { return }
    let current = order.firstIndex { $0.ref == selectedThread?.ref }
    let next = current.map { min(max($0 + offset, 0), order.count - 1) } ?? 0
    destination = .thread(order[next].ref)
  }

  // MARK: Drafts and settings of what is open

  /// Drafts belong to a thread, or to the project a new thread is for.
  private var draftKey: String {
    switch destination {
    case .thread(let ref): "\(ref.server) \(ref.id)"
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
      if case .newThread(let project?) = destination { return setup.model ?? server?.defaultModel(projectId: project.id) }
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
    guard server?.status == .online, !isSending, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    if case .newThread(let project) = destination { return project != nil && choice != nil }
    return selectedThread != nil
  }

  /// Sends the draft. It stays in the box when the server does not take it.
  func send(_ delivery: Command.Delivery = .auto) async {
    guard canSend else { return }
    let (key, text) = (draftKey, draft)
    isSending = true
    defer { isSending = false }
    var sent = false
    if case .newThread(let project?) = destination, let choice {
      sent = await launch(
        in: project, text: text, model: choice, mode: setup.mode, isPlanning: setup.isPlanning,
        inNewWorktree: setup.inNewWorktree)
      if sent { setup = Setup(mode: setup.mode) }
    } else if let thread = selectedThread {
      sent = await perform(.send(threadId: thread.id, text: text, delivery: delivery))
    }
    if sent, drafts[key] == text { drafts[key] = nil }
  }

  func stop() { if let id = openThread?.id.id { run(.stop(threadId: id)) } }

  func togglePin() {
    guard let thread = selectedThread else { return }
    run(thread.pinnedAt == nil ? .pin(threadId: thread.id) : .unpin(threadId: thread.id))
  }

  func toggleSettled() {
    guard let thread = selectedThread else { return }
    run(thread.isSettled ? .unsettle(threadId: thread.id) : .settle(threadId: thread.id))
  }

  /// The server that can use folders picked on this Mac.
  var localServer: Server? { servers.first(where: \.isThisMac) }

  func addProject(at url: URL) async {
    await deliver(Command.addProject(title: url.lastPathComponent, path: url.path(percentEncoded: false)), to: localServer)
  }

  /// Changes something on `server`, or on the server of what is open.
  func run(_ command: Command, on server: Server? = nil) { Task { await perform(command, on: server) } }

  @discardableResult func perform(_ command: Command, on server: Server? = nil) async -> Bool {
    await deliver(command.request(), to: server ?? self.server) != nil
  }

  /// Sends a change and returns the answer, or shows what went wrong.
  @discardableResult private func deliver(_ request: Command.Request, to server: Server?) async -> JSON? {
    do {
      return try await server?.deliver(request)
    } catch is CancellationError {
      return nil
    } catch {
      problem = error.localizedDescription
      return nil
    }
  }

  private func launch(in project: Ref, text: String, model: ModelChoice, mode: RuntimeMode, isPlanning: Bool, inNewWorktree: Bool) async -> Bool {
    let request = Command.launch(
      projectId: project.id, text: text, model: model, mode: mode, isPlanning: isPlanning, inNewWorktree: inNewWorktree)
    guard let id = await deliver(request, to: server(project.server))?["threadId"]?.string else { return false }
    destination = .thread(Ref(server: project.server, id: id))
    return true
  }
}
