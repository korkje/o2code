import AppKit
import O2Core
import SwiftUI
import T3Kit

/// What the branch, the checkout, a turn or a commit changed, live.
struct ChangesView: View {
  @Environment(AppModel.self) private var model
  /// The tab's value; see `ChangeSource`.
  let source: String
  @AppStorage(DiffDefault.key) private var remembered = ""

  var body: some View {
    if let server = model.server, let folder = model.folder {
      let shown = DiffDefault.source(source, remembered: remembered, hasThread: model.openThread != nil)
      let scope = ChangesStore.Scope(server: server.id, folder: folder, thread: model.openThread?.id.id, source: shown)
      ChangesContent(store: ChangesStore.store(for: scope), server: server).id(scope)
    } else {
      ContentUnavailableView("No Changes", systemImage: "plus.forwardslash.minus", description: Text("Pick a thread or a project to see its changes."))
    }
  }
}

private struct ChangesContent: View {
  @Environment(AppModel.self) private var model
  let store: ChangesStore
  let server: Server

  /// A digest of the checkout, so edits made while the tab is open show up.
  @State private var checkout = ""
  @State private var isFinding = false
  @State private var query = ""
  @State private var matches: [DiffMatch] = []
  @State private var matchNumber = 0
  @State private var showsFiles = false
  @State private var width = 400.0
  @AppStorage("diffFileTreeWidth") private var listWidth = 220.0
  @FocusState private var findFocused: Bool

  private var options: DiffOptions { .shared }
  private var source: ChangeSource { store.scope.source }
  @AppStorage(DiffDefault.key) private var remembered = ""

  private var turns: [Turn] { model.openThread.map { Turn.list($0.detail.runs) } ?? [] }

  /// The turn this view shows, if it shows one.
  private var turn: Turn? {
    switch source {
    case .latestTurn: turns.first
    case .turn(_, let number): turns.first { $0.number == number }
    default: nil
    }
  }

  /// Grows when the agent finishes changing something.
  private var activity: Int {
    guard let detail = model.openThread?.detail else { return 0 }
    return detail.entries.reduce(0) { count, entry in
      switch entry.content {
      case .fileChange, .command, .checkpoint: entry.isRunning ? count : count + 1
      default: count
      }
    }
  }

  private struct Request: Hashable {
    var checkout: String
    var activity: Int
    var connection: ObjectIdentifier?
    var turn: String?
    var ignoreWhitespace: Bool
  }

  var body: some View {
    VStack(spacing: 0) {
      bar
      if isFinding { findBar }
      if server.status != .online {
        Label(store.files.isEmpty ? "Not connected." : "Offline. Showing what was last read.", systemImage: "wifi.slash")
          .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
      }
      Divider()
      HStack(spacing: 0) {
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
        if showsList, !store.files.isEmpty {
          SideDivider(width: $listWidth, range: 160...max(160, width * 0.5))
          ChangedFiles(files: shownFiles, isBeside: true) { jump(to: $0) }
            .frame(width: min(listWidth, max(160, width * 0.36)))
        }
      }
    }
    .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    .task(
      id: Request(
        checkout: source.isTurn ? "" : checkout, activity: source.isTurn ? 0 : activity, connection: server.connection.map(ObjectIdentifier.init),
        turn: turn?.id, ignoreWhitespace: options.ignoreWhitespace)
    ) {
      // Edits come in bursts.
      if !store.files.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
      guard !Task.isCancelled else { return }
      store.load(server.connection, turn: turn)
      if !source.isTurn { await store.loadCommits(server.connection) }
    }
    // Follows whichever folder is being looked at.
    .task(id: [store.folder, server.connection.map { "\(ObjectIdentifier($0))" } ?? ""]) { await follow() }
    // Edits made in other apps change nothing the server reports, so coming back reads again, as in T3.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      if !source.isTurn { store.load(server.connection, turn: turn) }
    }
    .task(id: server.connection.map(ObjectIdentifier.init)) {
      if let thread = model.selectedThread {
        await store.loadRepositories(server.connection, projectId: thread.projectId, worktree: thread.worktree)
      }
    }
    .onChange(of: query) { search() }
    .onChange(of: store.revision) { if isFinding { search(keeping: true) } }
  }

  private func follow() async {
    guard !source.isTurn else { return }
    try? await server.connection?.stream(GitStatus.method, GitStatus.request(folder: store.folder)) { events in
      for event in events {
        guard let local = event["local"] else { continue }
        checkout = local.serialized()
        // Once a repository is chosen the status is that one's, and says nothing about the folder.
        if store.repository == nil, let isRepository = local["isRepo"]?.bool { store.folderIs(repository: isRepository) }
      }
    }
  }

  /// Beside the diff where both have room, else a popover.
  private var hasRoom: Bool { width >= 520 }
  private var showsList: Bool { hasRoom && options.showsList }

  /// Test files are left out when asked, except one that was jumped to, as in T3.
  private var hidden: Set<String> {
    guard options.hideTests else { return [] }
    return Set(store.files.map(\.path).filter { $0 != store.revealed && TestFiles.isTest($0) })
  }

  private var shownFiles: [DiffFile] {
    let hidden = hidden
    return store.files.filter { !hidden.contains($0.path) }
  }

  private func jump(to path: String) {
    store.unfold(path)
    store.jumpTo = path
  }

  private var allFolded: Bool { !shownFiles.isEmpty && shownFiles.allSatisfy { store.folded.contains($0.path) } }

  // MARK: The bar

  private var bar: some View {
    HStack(spacing: 8) {
      sourceMenu
      if !store.repositories.isEmpty { repositoryMenu }
      if case .branch = source { baseMenu }
      Spacer(minLength: 4)
      if store.isRefreshing { ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14) }
      if !store.files.isEmpty {
        let shown = shownFiles
        // The counts give way first where the buttons need the room.
        if width >= 430 { Counts(added: shown.reduce(0) { $0 + $1.additions }, removed: shown.reduce(0) { $0 + $1.deletions }).fixedSize() }
        toggle(
          options.split ? "Show Unified" : "Show Side by Side", symbol: options.split ? "rectangle" : "rectangle.split.2x1") { options.split.toggle() }
        toggle(
          allFolded ? "Expand All Files" : "Collapse All Files",
          symbol: allFolded ? "arrow.up.and.line.horizontal.and.arrow.down" : "arrow.down.and.line.horizontal.and.arrow.up"
        ) { store.foldAll(!allFolded) }
        if options.hideTests || store.files.contains(where: { TestFiles.isTest($0.path) }) {
          toggle(options.hideTests ? "Show Test Files" : "Hide Test Files", symbol: options.hideTests ? "flask.fill" : "flask") {
            options.hideTests.toggle()
          }
        }
        toggle("Changed Files", symbol: "list.bullet.indent") { if hasRoom { options.showsList.toggle() } else { showsFiles.toggle() } }
          .popover(isPresented: $showsFiles, arrowEdge: .bottom) {
            ChangedFiles(files: shownFiles) { path in
              showsFiles = false
              jump(to: path)
            }
          }
      }
      viewMenu
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .padding(.horizontal, 12).padding(.vertical, 6)
  }

  private func toggle(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
    Button(title, systemImage: symbol, action: action).help(title)
  }

  private func show(_ next: ChangeSource) {
    if let picked = DiffDefault.value(picking: next), !AppModel.isStudio { remembered = picked }
    // "Changes" is a tab without a source, so it says so when something else is remembered.
    model.show(Panel(.changes, next.value))
  }

  private var sourceTitle: String {
    switch source {
    case .branch: "Changes"
    case .uncommitted: "Uncommitted"
    case .latestTurn: "Latest Turn"
    case .turn(_, let number): "Turn \(number)"
    case .commit(let sha): store.commits?.first { $0.sha == sha }?.subject ?? "Commit \(sha.prefix(7))"
    }
  }

  private var sourceMenu: some View {
    Menu {
      Button("Changes") { show(.branch(base: nil)) }
      Button("Uncommitted") { show(.uncommitted) }
      if model.openThread != nil {
        Divider()
        Button("Latest Turn") { show(.latestTurn) }.disabled(turns.isEmpty)
        Menu("Turn") {
          if let thread = store.scope.thread {
            ForEach(turns) { turn in
              Button("Turn \(turn.number)  \(turn.completedAt?.formatted(date: .omitted, time: .shortened) ?? "")") {
                show(.turn(thread: thread, number: turn.number))
              }
            }
          }
        }
        .disabled(turns.isEmpty)
      }
      Menu("Commits") {
        if let commits = store.commits {
          if commits.isEmpty { Text("No commits on this branch.") }
          ForEach(commits) { commit in
            Button("\(commit.subject)  \(commit.sha.prefix(7))") { show(.commit(commit.sha)) }
          }
          if store.hasMoreCommits { Text("Showing the latest \(commits.count) commits.") }
        } else {
          Text("Loading commits…")
        }
      }
    } label: {
      Text(sourceTitle).lineLimit(1)
    }
    .menuStyle(.button)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: 180, alignment: .leading)
    .layoutPriority(1)
    .accessibilityLabel("Changes shown: \(sourceTitle)")
  }

  private var repositoryMenu: some View {
    let project = model.selectedThread.flatMap { model.project($0.projectRef)?.title } ?? "Project"
    return Menu {
      Button(source.isTurn ? "All Repositories" : project) { store.setRepository(nil) }
      Divider()
      ForEach(store.repositories) { repository in Button(repository.name) { store.setRepository(repository) } }
    } label: {
      Text(store.repository?.name ?? (source.isTurn ? "All Repositories" : project)).lineLimit(1)
    }
    .frame(maxWidth: 150, alignment: .leading)
    // Without it the menus beside it squeeze the name away.
    .layoutPriority(1)
    .help("Repository: \(store.repository?.name ?? project)")
  }

  private var baseMenu: some View {
    Menu {
      Button("Automatic") { store.setBase(nil) }
      Divider()
      if let branches = store.branches {
        ForEach(branches, id: \.self) { branch in Button(branch) { store.setBase(branch) } }
      } else {
        Text("Loading branches…")
      }
    } label: {
      Text(store.comparison.base ?? "Base Branch").lineLimit(1).truncationMode(.head)
    }
    .frame(maxWidth: 160, alignment: .leading)
    .layoutPriority(1)
    .help(store.comparison.base.map { "\(store.comparison.head ?? "HEAD") → \($0)" } ?? "Base Branch")
    .task(id: store.folder) { await store.loadBranches(server.connection) }
  }

  private var viewMenu: some View {
    Menu {
      Picker("Layout", selection: Bindable(options).split) {
        Text("Unified").tag(false)
        Text("Side by Side").tag(true)
      }
      .pickerStyle(.inline)
      // Side by side always wraps.
      Toggle("Wrap Lines", isOn: Bindable(options).wrap).disabled(options.split)
      Toggle("Hide Whitespace Changes", isOn: Bindable(options).ignoreWhitespace)
      Divider()
      Button("Collapse All Files") { store.foldAll(true) }
      Button("Expand All Files") { store.foldAll(false) }
      Divider()
      Button("Find…") { startFinding() }
      Button("Refresh") {
        store.load(server.connection, turn: turn)
        if !source.isTurn { Task { _ = try? await server.connection?.call("vcs.refreshStatus", ["cwd": .string(store.folder)]) } }
      }
    } label: {
      Label("View Options", systemImage: "ellipsis")
    }
    .menuIndicator(.hidden)
    .fixedSize()
    .help("View Options")
  }

  // MARK: The diff

  @ViewBuilder private var content: some View {
    if case .failed(let message) = store.phase {
      ContentUnavailableView {
        Label("Couldn’t Load Changes", systemImage: "exclamationmark.triangle")
      } description: {
        Text(message)
      } actions: {
        Button("Try Again") { store.load(server.connection, turn: turn) }
      }
    } else if store.files.isEmpty {
      if store.phase == .loading {
        ProgressView(loading).controlSize(.small)
      } else {
        ContentUnavailableView("No Changes", systemImage: "checkmark.circle", description: Text(emptyText))
      }
    } else if options.hideTests, shownFiles.isEmpty {
      ContentUnavailableView {
        Label("Only Test Files Changed", systemImage: "flask")
      } actions: {
        Button("Show Test Files") { options.hideTests = false }
      }
    } else {
      let comments = comments
      DiffTable(
        store: store, split: options.split, wrap: options.wrap, comments: comments.anchors, commentText: comments.text,
        hidden: hidden, query: isFinding ? query : "", match: isFinding ? matches[safe: matchNumber] : nil, actions: actions)
    }
  }

  private var loading: String {
    switch source {
    case .turn, .latestTurn: "Loading turn changes…"
    case .uncommitted: "Loading uncommitted changes…"
    case .commit: "Loading commit…"
    case .branch: "Loading changes…"
    }
  }

  private var emptyText: String {
    if !store.isRepository, store.repository == nil, !source.isTurn { return "This folder isn’t a Git repository." }
    return switch source {
    case .latestTurn where turns.isEmpty: "No turn has finished yet."
    case .turn, .latestTurn: "This turn didn’t change any files."
    case .uncommitted: "Everything is committed."
    case .commit: "This commit didn’t change any files."
    case .branch: options.ignoreWhitespace ? "Nothing differs from the base branch, apart from whitespace at most." : "Nothing differs from the base branch."
    }
  }

  // MARK: Comments

  private var sectionId: String {
    switch source {
    case .turn, .latestTurn: "turn:\(turn?.id ?? "")"
    case .commit(let sha): "commit:\(sha)"
    case .branch: "branch"
    case .uncommitted: "unstaged"
    }
  }

  private var sectionTitle: String {
    switch source {
    case .turn, .latestTurn: "Turn \(turn?.number ?? 0)"
    case .branch: "Changes"
    case .uncommitted: "Uncommitted"
    case .commit: sourceTitle
    }
  }

  private var comments: (anchors: [LineAnchor: [String]], text: [String: String]) {
    var anchors: [LineAnchor: [String]] = [:]
    var text: [String: String] = [:]
    for context in model.contexts {
      guard let comment = ReviewComment(context), comment.sectionId == sectionId, let anchor = comment.anchor else { continue }
      anchors[anchor, default: []].append(context.id)
      text[context.id] = comment.text
    }
    return (anchors, text)
  }

  private func comment(_ file: DiffFile, _ cells: [DiffCell], _ view: NSView, _ rect: NSRect) {
    let lines = cells.map(\.line)
    guard let first = cells.first, let last = cells.last else { return }
    // Rows count the folded lines between changes where the file can be unfolded, as in T3.
    func row(_ cell: DiffCell) -> Int {
      guard store.canExpand else { return cell.index ?? 0 }
      let line = cell.line
      let removed = file.patch.lines.count {
        $0.change == .delete && ($0.newAt < line.newAt || ($0.newAt == line.newAt && (line.change != .delete || $0.oldAt < line.oldAt)))
      }
      return line.newAt - 1 + removed
    }
    let (start, end) = (row(first), row(last))
    let draft = ReviewComment.diff(
      path: file.path, sectionId: sectionId, sectionTitle: sectionTitle, lines: lines, indexes: min(start, end)...max(start, end), text: "")
    let model = model
    CommentPopover.show("\(file.path)  \(draft.rangeLabel)", at: rect, of: view) { text in
      var comment = draft
      comment.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
      model.attach(comment.context())
    }
  }

  private var actions: DiffActions {
    let model = model
    let store = store
    let server = server
    return DiffActions(
      toggleFold: { store.toggleFold($0) },
      expand: { path, gap, direction in Task { await store.expand(path, gap: gap, direction) } },
      retry: { store.retry($0) },
      openFile: { path, line in model.showFile(FileMenu.absolute(path, in: store.folder == model.folder ? "" : store.folder), line: line) },
      fileMenu: { path, line in
        FileMenu.items(FileMenu.actions(FileMenu.absolute(path, in: store.folder == model.folder ? "" : store.folder), root: store.scope.folder, line: line, model: model))
      },
      comment: comment,
      editComment: { id, view, rect in
        guard let context = model.contexts.first(where: { $0.id == id }), var comment = ReviewComment(context) else { return }
        CommentPopover.show(
          "\(comment.filePath)  \(comment.rangeLabel)", text: comment.text, at: rect, of: view,
          save: { text in
            comment.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            model.attach(comment.context(id: id))
          },
          remove: { model.contexts.removeAll { $0.id == id } })
      },
      removeComment: { id in model.contexts.removeAll { $0.id == id } },
      picture: { path in
        guard let connection = server.connection,
          let data = try? await FileSaving.data(path, root: store.folder, server: server, connection: connection)
        else { return nil }
        return NSImage(data: data)
      },
      copyPath: { FileMenu.copy($0) },
      find: { action in
        _ = server
        find(action)
      })
  }

  // MARK: Finding

  private var findBar: some View {
    HStack(spacing: 6) {
      TextField("Find in changes", text: $query)
        .textFieldStyle(.roundedBorder)
        .focused($findFocused)
        .onSubmit { step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
        .onKeyPress(.escape) {
          stopFinding()
          return .handled
        }
      Text(query.isEmpty ? "" : matches.isEmpty ? "Not found" : "\(matchNumber + 1) of \(matches.count)\(store.isComplete ? "" : "+")")
        .font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
      Button("Previous Match", systemImage: "chevron.up") { step(-1) }.disabled(matches.isEmpty)
      Button("Next Match", systemImage: "chevron.down") { step(1) }.disabled(matches.isEmpty)
      Button("Done", action: stopFinding)
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .controlSize(.small)
    .padding(.horizontal, 12).padding(.bottom, 6)
  }

  private func startFinding() {
    isFinding = true
    findFocused = true
    store.wantAll()
    search()
  }

  private func stopFinding() {
    isFinding = false
    matches = []
  }

  private func find(_ action: NSTextFinder.Action) {
    switch action {
    case .showFindInterface: startFinding()
    case .nextMatch: if isFinding { step(1) } else { startFinding() }
    case .previousMatch: if isFinding { step(-1) } else { startFinding() }
    case .hideFindInterface: stopFinding()
    default: break
    }
  }

  private func search(keeping: Bool = false) {
    let previous = keeping ? matches[safe: matchNumber] : nil
    var found: [DiffMatch] = []
    if !query.isEmpty {
      // As unified rows, which hold every line once, the unfolded ones too. Folded files count.
      let unified = DiffRow.Options(split: false, canExpand: store.canExpand)
      let hidden = hidden
      search: for (number, file) in store.files.enumerated() where !hidden.contains(file.path) {
        for row in DiffRow.rows(of: file, at: number, reveals: store.reveals[file.path] ?? [:], comments: [:], options: unified) {
          guard row.kind == .line, let line = row.left?.line else { continue }
          let text = line.text as NSString
          var from = 0
          while from < text.length {
            let range = text.range(of: query, options: .caseInsensitive, range: NSRange(location: from, length: text.length - from))
            guard range.location != NSNotFound else { break }
            found.append(DiffMatch(path: file.path, old: line.old, new: line.new, range: range))
            from = range.upperBound
          }
          if found.count >= 5_000 { break search }
        }
      }
    }
    matches = found
    matchNumber = previous.flatMap { found.firstIndex(of: $0) } ?? 0
    if let match = found[safe: matchNumber], !keeping { store.unfold(match.path) }
  }

  private func step(_ by: Int) {
    guard !matches.isEmpty else { return }
    matchNumber = (matchNumber + by + matches.count) % matches.count
    store.unfold(matches[matchNumber].path)
  }
}

/// The changed files, to jump to one.
struct ChangedFiles: View {
  let files: [DiffFile]
  /// Beside the diff it fills what it is given; in a popover it has a size of its own.
  var isBeside = false
  let pick: (String) -> Void
  @State private var filter = ""
  @State private var selected: String?

  private var shown: [DiffFile] { filter.isEmpty ? files : files.filter { $0.path.localizedCaseInsensitiveContains(filter) } }

  var body: some View {
    VStack(spacing: 0) {
      SearchField("Filter Files", text: $filter)
        .padding(8)
        .onSubmit { if let path = selected ?? shown.first?.path { pick(path) } }
      List(shown, id: \.path, selection: $selected) { file in
        HStack(spacing: 6) {
          Image(systemName: symbol(file.patch.change)).foregroundStyle(color(file.patch.change)).frame(width: 14)
            .accessibilityLabel(name(file.patch.change))
          VStack(alignment: .leading, spacing: 0) {
            Text(file.path.split(separator: "/").last.map(String.init) ?? file.path).lineLimit(1)
            if let slash = file.path.lastIndex(of: "/") {
              Text(file.path[..<slash]).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
          }
          Spacer()
          Counts(added: file.additions, removed: file.deletions).fixedSize()
        }
        .contentShape(.rect)
        .onTapGesture { pick(file.path) }
        .accessibilityAction { pick(file.path) }
      }
      .onKeyPress(.return) {
        if let selected { pick(selected) }
        return .handled
      }
      Text(files.count == 1 ? "1 changed file" : "\(files.count) changed files").font(.caption).foregroundStyle(.secondary).padding(6)
    }
    .frame(width: isBeside ? nil : 340, height: isBeside ? nil : min(420, CGFloat(files.count) * 36 + 90))
  }

  private func symbol(_ change: PatchFile.Change) -> String {
    switch change {
    case .added: "plus.square"
    case .deleted: "minus.square"
    case .renamed: "arrow.right.square"
    case .modified: "dot.square"
    }
  }

  private func color(_ change: PatchFile.Change) -> Color {
    switch change {
    case .added: .green
    case .deleted: .red
    case .renamed, .modified: .secondary
    }
  }

  private func name(_ change: PatchFile.Change) -> String {
    switch change {
    case .added: "New"
    case .deleted: "Deleted"
    case .renamed: "Renamed"
    case .modified: "Modified"
    }
  }
}
