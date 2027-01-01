import AppKit
import Observation
import T3Kit

/// Everything the window shows: the servers, what is open, and what the person is writing.
@Observable package final class AppModel {
  package private(set) var servers: [Server] = []
  package private(set) var git: GitStatus?
  /// The server has said whether the folder is a repository.
  package private(set) var gitIsKnown = false
  /// A failed action, shown once in an alert.
  package var problem: String?

  package var destination: Destination? {
    didSet {
      guard destination != oldValue else { return }
      if !isTravelling, let oldValue {
        past = past.suffix(49) + [oldValue]
        future = []
      }
      // What was opened beside a new thread stays beside it once it has started.
      if case .newThread = oldValue, case .thread = destination, let oldValue, let destination, let tabs = panelSets[oldValue], panelSets[destination] == nil {
        panelSets[destination] = tabs
        panelSets[oldValue] = nil
      }
      if case .newThread(let project) = destination {
        // What was picked for an earlier thread says nothing about this one.
        if case .newThread = oldValue {} else {
          if draft.isEmpty, contexts.isEmpty { setup = Setup() }
          setup.group = nil
        }
        if let project { Task { await readProjectFile(project) } }
      }
      destinationChanged()
    }
  }
  private var past: [Destination] = []
  private var future: [Destination] = []
  private var isTravelling = false
  /// What is searched for in Settings.
  package var settingsQuery = ""
  package private(set) var openThread: ThreadModel?
  private var isVisiting = false
  /// Recently opened threads, so going back to one shows it at once while it refreshes.
  private var recentThreads: [ThreadModel] = [] {
    didSet { for old in oldValue where !recentThreads.contains(where: { $0 === old }) { old.kept = nil } }
  }
  private var drafts: [String: Draft] = [:]
  /// True when dev/studio.sh drives the app: settings stay unsaved and threads count as seen.
  package static let isStudio = ProcessInfo.processInfo.environment["O2_STUDIO"] != nil

  package var showsDetails = AppModel.saved("showsDetails", else: true) { didSet { save(showsDetails, "showsDetails") } }
  /// False where the thread is too narrow for the details card beside it. As in T3, the button then
  /// drops the card down, and that is remembered apart from the card beside the thread.
  package var fitsDetails = true { didSet { if fitsDetails { dropsDetails = false } } }
  package var dropsDetails = false
  package var detailsAreOpen: Bool {
    get { fitsDetails ? showsDetails : dropsDetails }
    set { if fitsDetails { showsDetails = newValue } else { dropsDetails = newValue } }
  }
  package var showsTerminal = false
  /// The terminal to bring forward in the drawer, by T3's id. The drawer clears it once it has.
  package var requestedTerminal: String?
  /// Whether the panel on the right is open. Every thread and page keeps its own.
  package var showsInspector: Bool {
    get { panels.isShown }
    set { if newValue != panels.isShown { panels.isShown = newValue } }
  }
  private var panelSets: [Destination: PanelSet] = PanelSet.read(AppModel.saved("panels", else: Data())) {
    didSet { if !Self.isStudio { save(PanelSet.data(panelSets), "panels") } }
  }
  /// The settings pane in view, by id.
  package var settingsPane: String? = AppModel.saved("settingsPane", else: nil) { didSet { if let settingsPane { save(settingsPane, "settingsPane") } } }
  /// The setting a search asked for, until its pane has brought it into view.
  package var foundSetting: String?
  package var search = ""
  /// Show the threads of one server or one project only.
  package var serverFilter: Server.ID?
  package var projectFilter: Ref?
  /// The shelves at the bottom of the sidebar that are unfolded. T3 starts with all of them folded too.
  package private(set) var openShelves = Set((UserDefaults.standard.stringArray(forKey: "openShelves") ?? []).compactMap(ThreadSummary.Shelf.init))
  package var settledLimit = 10
  /// Project folders of the sidebar that are closed, and those that show all of their threads.
  package private(set) var closedFolders = Set(isStudio ? [] : UserDefaults.standard.stringArray(forKey: "closedFolders") ?? [])
  package private(set) var fullFolders: Set<String> = []
  package private(set) var closedGroups = Set(isStudio ? [] : UserDefaults.standard.stringArray(forKey: "closedGroups") ?? [])
  /// The group being made, for the threads that will join it.
  package var naming: GroupNaming?
  package var editingGroup: ThreadGroup?
  /// The thread that is being taken to another project.
  package var relocation: Relocation?
  /// The thread being dragged in the sidebar.
  package private(set) var dragged: Ref?
  /// The group being dragged there, by its heading.
  package private(set) var draggedGroup: GroupDrag?
  private var move: ThreadMove?
  /// Several threads picked in the sidebar to act on together. Empty when it is just the open one.
  package var picked: Set<Ref> = []
  /// The thread whose title is being edited in the sidebar.
  package var renaming: Ref?
  /// Threads waiting for a wake time in the snooze sheet.
  package var snoozing: [Ref] = []
  /// What to do to some threads once that is confirmed.
  package var asking: ThreadQuestion?
  package var undoNotice: UndoNotice?
  /// The message to go back to, once the person has said what happens to the files.
  package var rewinding: Entry?

  /// Called when the threads of a server changed.
  @ObservationIgnored package var onThreads: (Server) -> Void = { _ in }

  private let store: SessionStore

  package init(store: SessionStore) { self.store = store }

  // MARK: Servers

  package func start() { for saved in store.load() { add(saved) } }

  package func pair(link: String, isThisMac: Bool = false) async throws {
    let session = try await Pairing.pair(link: link, clientName: "O2 Code on \(Host.current().localizedName ?? "Mac")")
    let base = session.server.base
    let server = add(SavedServer(session: session, name: base.host() ?? "T3", isThisMac: isThisMac || LocalT3.isLoopback(base)))
    try save()
    // The name in the list is right from the start when the server answers at once.
    for _ in 0..<40 where server.environmentId == nil { try? await Task.sleep(for: .milliseconds(50)) }
    if self.server(server.id) !== server { throw AlreadyConnected(name: server.name) }
  }

  package struct AlreadyConnected: LocalizedError {
    package let name: String
    package var errorDescription: String? { "\(name) is already connected." }
  }

  package func connectThisMac() async throws { try await pair(link: try await LocalT3.pairingLink(), isThisMac: true) }

  @discardableResult private func add(_ saved: SavedServer) -> Server {
    let server = Server(saved)
    server.onConnection = { [weak self] server in
      if self?.openThread?.id.server == server.id, let connection = server.connection { self?.openThread?.attach(connection) }
    }
    server.onShell = { [weak self] in
      self?.visitOpenThread()
      self?.onThreads($0)
    }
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

  package func remove(_ server: Server) {
    server.close()
    servers.removeAll { $0 === server }
    recentThreads.removeAll { $0.id.server == server.id }
    if self.server == nil, destination != .settings { destination = nil }
    if serverFilter == server.id { serverFilter = nil }
    if projectFilter?.server == server.id { projectFilter = nil }
    do { try save() } catch { problem = error.localizedDescription }
  }

  /// Paired through a network address, a server can still turn out to be on this Mac.
  package func foundHere(_ server: Server) {
    server.isThisMac = true
    try? save()
  }

  private func save() throws { try store.save(servers.map(\.saved)) }

  package func server(_ id: Server.ID?) -> Server? { servers.first { $0.id == id } }

  /// The server of what is open.
  package var server: Server? {
    switch destination {
    case .thread(let ref): server(ref.server)
    case .newThread(let ref): server(ref?.server)
    default: nil
    }
  }

  /// The shortcuts of the commands now, by id. The menu bar decides them, from T3's own settings.
  package var shortcuts: [String: AppCommand.Shortcut] = [:]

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
    recentThreads = [model] + recentThreads.filter { $0.id != id }.prefix(7)
    openThread = model
    if let connection = server?.connection { model.attach(connection) }
    visitOpenThread()
  }

  /// Marks the open thread as read once a person can see it.
  package func visitOpenThread() {
    guard let thread = selectedThread, thread.isUnread, !isVisiting, NSApp.isActive || Self.isStudio else { return }
    isVisiting = true
    Task {
      await perform(.visit(threadId: thread.id))
      isVisiting = false
    }
  }

  package var canGoBack: Bool { !past.isEmpty }
  package var canGoForward: Bool { !future.isEmpty }
  package func goBack() { travel(from: \.past, to: \.future) }
  package func goForward() { travel(from: \.future, to: \.past) }

  private func travel(from: ReferenceWritableKeyPath<AppModel, [Destination]>, to: ReferenceWritableKeyPath<AppModel, [Destination]>) {
    // Threads that are gone since are passed over.
    while let next = self[keyPath: from].popLast() {
      if case .thread(let ref) = next, server(ref.server)?.shell.threads[ref.id] == nil { continue }
      if let destination { self[keyPath: to].append(destination) }
      isTravelling = true
      destination = next
      isTravelling = false
      return
    }
  }

  /// Settings and the pages lie in front of the thread. This leads back to it.
  package func leavePage() {
    guard destination?.isPage == true else { return }
    destination = past.last { place in
      if case .thread(let ref) = place { return server(ref.server)?.shell.threads[ref.id] != nil }
      return !place.isPage
    }
  }

  /// Opens a page, or leads back to the thread when it is open already.
  package func toggle(page: Destination) { if destination == page { leavePage() } else { destination = page } }

  /// As in T3: the project the list is narrowed to, the only one there is, or else the person is asked.
  /// With `here` it is the project of what is open.
  package func askForNewThread(here: Bool = false) {
    if here { newThread() } else if let project = projectFilter ?? (projects.count == 1 ? projects[0].ref : nil) { newThread(in: project) } else { asksForProject = true }
  }
  /// The palette lists the projects to start a thread in.
  package var asksForProject = false
  /// The person is choosing a folder to add as a project.
  package var isAddingProject = false

  package func newThread() { newThread(in: selectedThread?.projectRef ?? projectFilter ?? projects.first?.ref) }

  package func newThread(in project: Ref?, group: ThreadGroup? = nil) {
    destination = .newThread(project)
    setup.group = group
  }

  private static func saved<Value>(_ key: String, else value: Value) -> Value {
    isStudio ? value : UserDefaults.standard.object(forKey: key) as? Value ?? value
  }

  private func save(_ value: Any, _ key: String) {
    if !Self.isStudio { UserDefaults.standard.set(value, forKey: key) }
  }

  /// The tabs on the right. Every thread and page keeps its own.
  package var panels: PanelSet {
    get { destination.flatMap { panelSets[$0] } ?? PanelSet() }
    set { if let destination { panelSets[destination] = newValue } }
  }

  /// The tab last asked for, which may take the keyboard. One that only came back with its thread may not.
  @ObservationIgnored package var askedFor: Panel.ID?

  /// Opens a tab on the right, or brings it forward when it is open already.
  package func show(_ panel: Panel) {
    askedFor = panel.id
    if let index = panels.open.firstIndex(where: { $0.id == panel.id }) { panels.open[index] = panel } else { panels.open.append(panel) }
    panels.selectedId = panel.id
    showsInspector = true
  }

  package func close(_ panel: Panel) {
    guard let destination, let index = panels.open.firstIndex(where: { $0.id == panel.id }) else { return }
    panels.open.remove(at: index)
    closedPanels = closedPanels.suffix(19) + [(destination, panel)]
    if panels.selectedId == panel.id { panels.selectedId = panels.open[safe: max(index - 1, 0)]?.id }
    if panels.open.isEmpty { showsInspector = false }
    Extensions.app.panelClosing[panel.kind]?.closed(panel, destination, self)
  }

  /// A tab that waits for an answer before it closes.
  package var closingPanel: (panel: Panel, title: String, message: String)?

  /// Closes a tab, and asks first when that ends something.
  package func askToClose(_ panel: Panel) {
    guard let destination else { return }
    if let question = Extensions.app.panelClosing[panel.kind]?.question(panel, destination, self) {
      closingPanel = (panel, question.title, question.message)
    } else {
      close(panel)
    }
  }

  /// Tabs closed on the right, last closed last, to open again.
  private var closedPanels: [(place: Destination, panel: Panel)] = []
  package var canReopenPanel: Bool { closedPanels.contains { $0.place == destination } }
  package func reopenPanel() {
    guard let index = closedPanels.lastIndex(where: { $0.place == destination }) else { return }
    show(closedPanels.remove(at: index).panel)
  }

  // MARK: The open thread's folder

  /// The checkout the open thread or the new thread's project works in.
  package var folder: String? {
    switch destination {
    case .thread: selectedThread.flatMap { $0.worktree ?? project($0.projectRef)?.path }
    case .newThread(let project): self.project(project)?.path
    default: nil
    }
  }

  package func followGit(in folder: String) async {
    (git, gitIsKnown) = (nil, false)
    try? await server?.connection?.stream(GitStatus.method, GitStatus.request(folder: folder)) { events in
      for event in events where event["local"] != nil { (git, gitIsKnown) = (GitStatus(event: event), true) }
    }
  }

  /// The open folder is a repository, or the server has not said yet.
  package var hasGit: Bool { git != nil || !gitIsKnown }

  /// Whether the thread's folder is a repository. Until the server has answered, the branch the thread
  /// was given speaks for it. Threads without a project share a folder that never gets Git.
  package func hasRepository(_ thread: ThreadSummary) -> Bool {
    guard folder != nil, project(thread.projectRef)?.isScratch != true else { return false }
    return gitIsKnown ? git != nil : git != nil || thread.branch != nil || thread.worktree != nil
  }

  package func open(_ path: String, in editor: String, line: Int? = nil) {
    let connection = server?.connection
    Task {
      do { try await connection?.open(path, in: editor, line: line) } catch { problem = error.localizedDescription }
    }
  }

  /// Web links go to the browser. Anything else an agent links to is a file on the server's
  /// machine, which only makes sense to open when that is this Mac.
  package func open(link: URL) {
    if let target = ThreadLink(link), let server = servers.first(where: { $0.environmentId == target.environmentId }), server.shell.threads[target.threadId] != nil {
      destination = .thread(Ref(server: server.id, id: target.threadId))
      return
    }
    if Extensions.app.linkHandlers.contains(where: { $0(link, self) }) { return }
    if let scheme = link.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
      NSWorkspace.shared.open(link)
      return
    }
    guard link.scheme == nil || link.isFileURL, let server, let editor = server.editor else { return NSSound.beep() }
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

  package func project(_ ref: Ref?) -> Project? { server(ref?.server)?.project(ref?.id) }
  package var selectedThread: ThreadSummary? { if case .thread(let ref) = destination { thread(ref) } else { nil } }
  package func thread(_ ref: Ref) -> ThreadSummary? { server(ref.server)?.shell.threads[ref.id] }

  /// Projects of all servers, in the order the person chose.
  package var projects: [Project] {
    let named = servers.flatMap(\.shell.projects).filter { !$0.isArchived }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    func newest(_ date: (Project) -> Date) -> [Project] {
      named.enumerated().map { ($0.element, date($0.element), $0.offset) }.sorted { ($1.1, $0.2) < ($0.1, $1.2) }.map(\.0)
    }
    switch Choices.shared.projectOrder {
    case .name: return named
    case .created: return newest(\.createdAt)
    case .recent:
      let used = Dictionary(servers.flatMap(\.shell.threads.values).map { ($0.projectRef, $0.lastMessageAt) }, uniquingKeysWith: max)
      return newest { used[$0.ref] ?? $0.createdAt }
    }
  }

  package func shelves(now: Date) -> ThreadShelves {
    let shelves = shelvesOnServer(now: now)
    return move?.applied(to: shelves) ?? shelves
  }

  private func shelvesOnServer(now: Date) -> ThreadShelves {
    let threads = withoutMovedCopies(
      servers.filter { serverFilter == nil || $0.id == serverFilter }.flatMap(\.listed)
        .filter { projectFilter == nil || $0.projectRef == projectFilter })
    let separates = Choices.shared.showsWorkingSection
    guard !search.isEmpty else { return ThreadShelves(threads, now: now, separatesWorking: separates) }
    return ThreadShelves(
      threads.filter {
        $0.title.localizedStandardContains(search) || ($0.branch ?? "").localizedStandardContains(search)
          || (project($0.projectRef)?.title ?? "").localizedStandardContains(search)
      }, now: now, separatesWorking: separates)
  }

  /// A thread that moved to another machine is listed once, where it continues. The copy it left
  /// stays while that place is not in the list.
  private func withoutMovedCopies(_ threads: [ThreadSummary]) -> [ThreadSummary] {
    guard threads.contains(where: { $0.departure?.state == .departed }) else { return threads }
    let listed = Set(threads.filter { !$0.isArchived && !$0.isChild }.map(\.ref))
    return threads.filter { thread in
      guard let departure = thread.departure, departure.state == .departed, let id = departure.threadId,
        let there = servers.first(where: { $0.environmentId == departure.environmentId })
      else { return true }
      return !listed.contains(Ref(server: there.id, id: id))
    }
  }

  /// The threads in the order the sidebar shows them.
  package var visibleOrder: [ThreadSummary] {
    let shelves = shelves(now: .now)
    let active = Choices.shared.groupsByProject ? folders(shelves).flatMap(rows) : ordered(.active, in: shelves)
    return ordered(.pinned, in: shelves) + active + [.working, .snoozed, .settled].flatMap { rows(of: $0, in: shelves) }
  }

  // MARK: Project folders

  package func folders(_ shelves: ThreadShelves) -> [ProjectFolder] {
    ProjectFolder.sort(shelves.active, projects: projects, kept: search.isEmpty ? projectFilter : nil)
  }

  package func isOpen(_ folder: ProjectFolder) -> Bool { !closedFolders.contains(folder.id) || !search.isEmpty }

  package func rows(of folder: ProjectFolder) -> [ThreadSummary] {
    folder.shown(isOpen: isOpen(folder), showsAll: fullFolders.contains(folder.id) || !search.isEmpty, selected: selectedThread?.ref)
  }

  package func toggle(_ folder: ProjectFolder) {
    closedFolders.formSymmetricDifference([folder.id])
    if !Self.isStudio { UserDefaults.standard.set(closedFolders.sorted(), forKey: "closedFolders") }
  }

  package func toggleAll(of folder: ProjectFolder) { fullFolders.formSymmetricDifference([folder.id]) }

  // MARK: Groups

  package func parts(of shelf: ThreadSummary.Shelf, in shelves: ThreadShelves) -> [ShelfPart] {
    shelves.parts(of: shelf)
  }

  private func ordered(_ shelf: ThreadSummary.Shelf, in shelves: ThreadShelves) -> [ThreadSummary] {
    parts(of: shelf, in: shelves).flatMap { part in
      switch part {
      case .thread(let thread): [thread]
      case .group(let group, let members): rows(of: group, members)
      }
    }
  }

  package func isOpen(_ group: ThreadGroup) -> Bool { !closedGroups.contains(group.id) || !search.isEmpty }

  /// The open thread stays in sight when its group is closed.
  package func rows(of group: ThreadGroup, _ members: [ThreadSummary]) -> [ThreadSummary] {
    isOpen(group) ? members : members.filter { $0.ref == selectedThread?.ref }
  }

  package func toggle(_ group: ThreadGroup) {
    closedGroups.formSymmetricDifference([group.id])
    if !Self.isStudio { UserDefaults.standard.set(closedGroups.sorted(), forKey: "closedGroups") }
  }

  // MARK: Moving

  /// Moves a dragged thread, and shows it in its new place while the servers catch up.
  package func drop(_ ref: Ref, on shelf: ThreadSummary.Shelf, at index: Int) {
    guard move == nil, let thread = server(ref.server)?.listed.first(where: { $0.id == ref.id }) else { return }
    if thread.group != nil {
      // Out of its group first. It then has a place of its own, to be dragged from again.
      switch shelf {
      case .settled: settle([ref])
      case .pinned where thread.pinnedAt == nil: togglePin([ref])
      default: setGroup([ref], to: nil)
      }
      return
    }
    let now = Date.now
    // Folders have an order of their own.
    if shelf == .active, Choices.shared.groupsByProject, shelves(now: now).active.contains(where: { $0.ref == ref }) { return }
    carryOut(ThreadMove(thread, to: shelf, at: index, shown: shelves(now: now), all: everyShelf(now), now: now) { server($0)?.status == .online })
  }

  /// Moves a dragged group within its shelf.
  package func drop(_ group: ThreadGroup.ID, on shelf: ThreadSummary.Shelf, at index: Int) {
    guard move == nil else { return }
    let now = Date.now
    carryOut(ThreadMove(group: group, on: shelf, at: index, shown: shelves(now: now), all: everyShelf(now), now: now) { server($0)?.status == .online })
  }

  /// With the threads that a filter hides, whose places are taken.
  private func everyShelf(_ now: Date) -> ThreadShelves {
    ThreadShelves(withoutMovedCopies(servers.flatMap(\.listed)), now: now, separatesWorking: Choices.shared.showsWorkingSection)
  }

  private func carryOut(_ next: ThreadMove?) {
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
        if next.isDone(in: shelves) { return }
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
  }

  package func toggle(_ shelf: ThreadSummary.Shelf) {
    openShelves.formSymmetricDifference([shelf])
    if !Self.isStudio { UserDefaults.standard.set(openShelves.map(\.rawValue), forKey: "openShelves") }
  }

  /// What a shelf at the bottom shows. The open thread stays in sight when its shelf is folded.
  package func rows(of shelf: ThreadSummary.Shelf, in shelves: ThreadShelves) -> [ThreadSummary] {
    let threads = shelves[shelf]
    if !search.isEmpty { return threads }
    let limit = !openShelves.contains(shelf) ? 0 : shelf == .settled ? settledLimit : threads.count
    return threads.prefix(limit) + threads.dropFirst(limit).filter { $0.ref == selectedThread?.ref }
  }

  /// Called when the list starts a drag. Nothing tells when it ends, so this watches the button.
  package func dragStarted(_ ref: Ref) {
    dragged = ref
    Task {
      await dragEnd()
      if dragged == ref { dragged = nil }
    }
  }

  package func dragStarted(_ group: ThreadGroup, on shelf: ThreadSummary.Shelf) {
    let drag = GroupDrag(group: group.id, shelf: shelf)
    draggedGroup = drag
    Task {
      await dragEnd()
      if draggedGroup == drag { draggedGroup = nil }
    }
  }

  private func dragEnd() async {
    while NSEvent.pressedMouseButtons & 1 == 1 { try? await Task.sleep(for: .milliseconds(100)) }
    // The drop itself comes right after the release.
    try? await Task.sleep(for: .milliseconds(400))
  }

  package func step(_ offset: Int) {
    let order = visibleOrder
    guard !order.isEmpty else { return }
    let current = order.firstIndex { $0.ref == selectedThread?.ref }
    let next = current.map { ($0 + offset + order.count) % order.count } ?? 0
    destination = .thread(order[next].ref)
  }

  // MARK: Drafts and settings of what is open

  /// Drafts belong to a thread, or to the project a new thread is for.
  private var draftKey: String {
    switch destination {
    case .thread(let ref): key(ref)
    case .newThread: "new"
    default: ""
    }
  }

  package struct Draft {
    package var text = ""
    package var contexts: [DraftContext] = []
    package var isEmpty: Bool { contexts.isEmpty && text.allSatisfy(\.isWhitespace) }
  }

  // Side chats have a message of their own while another thread is open.
  private func key(_ ref: Ref) -> String { "\(ref.server) \(ref.id)" }
  package func sideDraft(_ ref: Ref) -> Draft { drafts[key(ref)] ?? Draft() }
  package func setSideDraft(_ ref: Ref, _ change: (inout Draft) -> Void) { change(&drafts[key(ref), default: Draft()]) }

  package func sendSide(_ ref: Ref) async {
    let draft = sideDraft(ref)
    guard !draft.isEmpty else { return }
    let quotes = draft.contexts.compactMap { $0.fields["link"]?.string }
    let text = (quotes + [draft.text.trimmingCharacters(in: .whitespacesAndNewlines)]).filter { !$0.isEmpty }.joined(separator: "\n\n")
    if await perform(.send(threadId: ref.id, text: text, delivery: .auto), on: server(ref.server)), sideDraft(ref).text == draft.text { drafts[key(ref)] = nil }
  }

  package var draft: String {
    get { drafts[draftKey]?.text ?? "" }
    set { drafts[draftKey, default: Draft()].text = newValue }
  }

  /// What is attached to the draft, such as a file, a quote or a comment on a line.
  package var contexts: [DraftContext] {
    get { drafts[draftKey]?.contexts ?? [] }
    set { drafts[draftKey, default: Draft()].contexts = newValue }
  }

  /// Puts something beside the message being written, from anywhere in the app.
  package func attach(_ context: DraftContext) {
    contexts.removeAll { $0.id == context.id }
    contexts.append(context)
  }

  /// How the next thread starts. An open thread keeps these on the server instead. What nobody
  /// picked follows the settings.
  package struct Setup {
    package var model: ModelChoice?
    package var mode: RuntimeMode?
    package var isPlanning = false
    package var inNewWorktree: Bool?
    package var group: ThreadGroup?
  }
  private var setup = Setup()
  private var startingProject: Ref? { if case .newThread(let project) = destination { project } else { nil } }

  /// The group a new thread joins, as it is named now.
  package var startingGroup: ThreadGroup? {
    get {
      guard let group = setup.group, let startingProject, server(startingProject.server)?.hasGroups == true else { return nil }
      return openGroups.first { $0.id == group.id } ?? group
    }
    set { setup.group = newValue }
  }

  /// The projects whose t3.json starts threads in a new worktree. The settings go before it.
  private var worktreeProjects: Set<Ref> = []
  private func readProjectFile(_ ref: Ref) async {
    guard let server = server(ref.server), let path = server.project(ref.id)?.path, let connection = server.connection,
      let answer = try? await connection.call("projects.readFile", ["cwd": .string(path), "relativePath": "t3.json", "allowMissing": true])
    else { return }
    let file = answer["contents"]?.string.flatMap { try? JSON.parse($0) }
    if file?["defaultThreadEnvMode"] == "worktree" { worktreeProjects.insert(ref) } else { worktreeProjects.remove(ref) }
  }

  package var choice: ModelChoice? {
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

  package var mode: RuntimeMode {
    get {
      if let thread = selectedThread { return thread.mode }
      return setup.mode ?? startingProject.flatMap { server($0.server)?.defaultMode(projectId: $0.id) } ?? .askFirst
    }
    set { if let thread = selectedThread { run(.setMode(threadId: thread.id, newValue)) } else { setup.mode = newValue } }
  }

  package var isPlanning: Bool {
    get { selectedThread?.isPlanning ?? setup.isPlanning }
    set { if let thread = selectedThread { run(.setPlanning(threadId: thread.id, newValue)) } else { setup.isPlanning = newValue } }
  }

  package var inNewWorktree: Bool {
    get {
      setup.inNewWorktree ?? startingProject.map { ref in
        server(ref.server)?.startDefaults(projectId: ref.id).inNewWorktree ?? worktreeProjects.contains(ref)
      } ?? false
    }
    set { setup.inNewWorktree = newValue }
  }

  // MARK: Changing

  package private(set) var isSending = false

  package var canSend: Bool {
    guard server?.status == .online, !isSending, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    if case .newThread(let project) = destination { return project != nil && choice != nil }
    return selectedThread.map { $0.departure?.closesComposer != true } ?? false
  }

  /// Sends the draft. It stays in the box when the server does not take it.
  package func send(_ delivery: Command.Delivery = .auto) async {
    guard canSend else { return }
    let (key, text) = (draftKey, draft)
    isSending = true
    defer { isSending = false }
    var sent = false
    if case .newThread(let project?) = destination, let choice {
      sent = await launch(
        in: project, text: text, model: choice, mode: mode, isPlanning: setup.isPlanning,
        inNewWorktree: inNewWorktree)
      if sent { setup = Setup() }
    } else if let thread = selectedThread {
      if delivery != .queue { openThread?.awaitsOwnMessage = true }
      sent = await perform(.send(threadId: thread.id, text: text, delivery: delivery))
    }
    if sent, drafts[key]?.text == text { drafts[key] = nil }
  }

  package func stop() { if let id = openThread?.id.id { run(.stop(threadId: id)) } }

  /// The server that can use folders picked on this Mac.
  package var localServer: Server? { servers.first(where: \.isThisMac) }

  package func addProject(at url: URL) async {
    await deliver(Command.addProject(title: url.lastPathComponent, path: url.path(percentEncoded: false)), to: localServer)
  }

  /// Changes something on `server`, or on the server of what is open.
  package func run(_ command: Command, on server: Server? = nil) { Task { await perform(command, on: server) } }

  @discardableResult package func perform(_ command: Command, on server: Server? = nil) async -> Bool {
    await deliver(command.request(), to: server ?? self.server) != nil
  }

  /// Sends a change and returns the answer, or shows what went wrong.
  @discardableResult package func deliver(_ request: Command.Request, to server: Server?) async -> JSON? {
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
      projectId: project.id, text: text, model: model, mode: mode, isPlanning: isPlanning, inNewWorktree: inNewWorktree, group: startingGroup)
    guard let id = await deliver(request, to: server(project.server))?["threadId"]?.string else { return false }
    destination = .thread(Ref(server: project.server, id: id))
    return true
  }
}

/// Something attached to a message, as T3's composer context records (packages/contracts/src/composerContext.ts).
package struct DraftContext: Identifiable, Hashable {
  /// Letters, digits, - and _.
  package var id: String
  /// T3's kind: image, file, terminal, review-comment, mention, thread, response and so on.
  package var kind: String
  /// What the chip in the message box says.
  package var label: String
  /// The other fields of T3's record for this kind.
  package var fields: [String: JSON]

  package init(id: String = UUID().uuidString.lowercased(), kind: String, label: String, fields: [String: JSON] = [:]) {
    self.id = id
    self.kind = kind
    self.label = label
    self.fields = fields
  }
}

extension Array {
  package nonisolated subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

package struct GroupDrag: Equatable {
  package let group: ThreadGroup.ID
  package let shelf: ThreadSummary.Shelf
}
