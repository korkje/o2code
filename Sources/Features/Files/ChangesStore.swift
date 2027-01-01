import Foundation
import Observation
import O2Core
import T3Kit

/// How diffs are shown. T3 ignores whitespace and wraps lines unless told otherwise.
@Observable final class DiffOptions {
  static let shared = DiffOptions()
  var split = read("diffSplit", false) { didSet { save(split, "diffSplit") } }
  var wrap = read("diffWrap", true) { didSet { save(wrap, "diffWrap") } }
  var ignoreWhitespace = read("diffIgnoreWhitespace", true) { didSet { save(ignoreWhitespace, "diffIgnoreWhitespace") } }
  var hideTests = read("diffHideTestFiles", false) { didSet { save(hideTests, "diffHideTestFiles") } }
  /// The list of changed files beside the diff, where there is room for it.
  var showsList = read("diffFileTree", false) { didSet { save(showsList, "diffFileTree") } }

  /// Files start folded, as in T3.
  var startsFolded = read("diffFilesCollapsed", true) { didSet { save(startsFolded, "diffFilesCollapsed") } }

  /// The settings write the same choices.
  private init() {
    NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main) { _ in
      MainActor.assumeIsolated { DiffOptions.shared.reread() }
    }
  }

  private func reread() {
    guard !AppModel.isStudio else { return }
    let now = (Self.read("diffSplit", false), Self.read("diffWrap", true), Self.read("diffIgnoreWhitespace", true))
    let folded = Self.read("diffFilesCollapsed", true)
    if folded != startsFolded { startsFolded = folded }
    if now.0 != split { split = now.0 }
    if now.1 != wrap { wrap = now.1 }
    if now.2 != ignoreWhitespace { ignoreWhitespace = now.2 }
  }

  private static func read(_ key: String, _ fallback: Bool) -> Bool {
    UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
  }

  private func save(_ value: Bool, _ key: String) {
    if !AppModel.isStudio { UserDefaults.standard.set(value, forKey: key) }
  }
}

/// T3 makes Changes, Uncommitted or Latest turn, once picked, what the next thread starts on.
nonisolated enum DiffDefault {
  static let key = "diffSource"

  /// A tab without a source of its own shows the one picked last.
  static func source(_ value: String, remembered: String, hasThread: Bool) -> ChangeSource {
    guard value.isEmpty else { return ChangeSource(value) }
    let picked = ChangeSource(remembered)
    return picked == .latestTurn && !hasThread ? .branch(base: nil) : picked
  }

  /// What picking a source remembers; nil leaves the choice as it was.
  static func value(picking source: ChangeSource) -> String? {
    switch source {
    case .branch(nil): ""
    case .uncommitted, .latestTurn: source.value
    default: nil
    }
  }
}

/// The changes of one source in one folder. It outlives the view, so a tab comes back as it was left.
@Observable final class ChangesStore {
  struct Scope: Hashable {
    var server: String
    var folder: String
    var thread: String?
    var source: ChangeSource
  }

  private static var stores: [Scope: ChangesStore] = [:]
  private static var recent: [Scope] = []

  static func store(for scope: Scope) -> ChangesStore {
    let store = stores[scope] ?? ChangesStore(scope)
    stores[scope] = store
    recent.removeAll { $0 == scope }
    recent.append(scope)
    if recent.count > 12 { stores[recent.removeFirst()] = nil }
    return store
  }

  /// The one looked at last.
  static var current: ChangesStore? { recent.last.flatMap { stores[$0] } }

  enum Phase: Equatable { case loading, ready, failed(String) }

  let scope: Scope
  private(set) var files: [DiffFile] = []
  private(set) var phase = Phase.loading
  private(set) var isRefreshing = false
  /// Grows when the rows need to be built again.
  private(set) var revision = 0
  private(set) var folded: Set<String> = []
  /// Files the person unfolded, which stay so when they come back after a refresh.
  private var opened: Set<String> = []
  private(set) var reveals: [String: [Int: Reveal]] = [:]
  /// Repositories besides the thread's folder, and the one looked at.
  private(set) var repositories: [Repository] = []
  private(set) var repository: Repository?
  private(set) var base: String?
  private(set) var comparison = Comparison(kind: "working-tree")
  private(set) var commits: [Commit]?
  private(set) var hasMoreCommits = false
  private(set) var branches: [String]?
  /// Whether the thread's own folder is a git repository, as far as the server has said.
  private(set) var isRepository = true

  /// Where the view was scrolled to.
  var anchor: (row: DiffRow, offset: Double)?
  /// A file to bring into view once it is listed.
  var jumpTo: String? { didSet { if let jumpTo { (revealed, _) = (jumpTo, unfold(jumpTo)) } } }
  /// The file last jumped to, which stays listed whatever is hidden.
  private(set) var revealed: String?

  private var loading: Task<Void, Never>?
  private var workers = 0
  private var generation = 0
  /// Patches still to be read, in review order.
  private var pending: [FileStat] = []
  private var wanted: [String] = []
  private var connection: Connection?
  private var turn: Turn?

  private init(_ scope: Scope) {
    self.scope = scope
    if case .branch(let base) = scope.source { self.base = base }
  }

  var folder: String { repository?.path ?? scope.folder }
  /// Only uncommitted and branch changes end at the working tree.
  var showsPictures: Bool { !scope.source.isTurn && commit == nil }
  var additions: Int { files.reduce(0) { $0 + $1.additions } }
  var deletions: Int { files.reduce(0) { $0 + $1.deletions } }

  /// The kind of git comparison this source reads.
  private var kind: String {
    switch scope.source {
    case .uncommitted: "working-tree"
    case .commit: "commit"
    default: "branch-range"
    }
  }

  private var commit: String? { if case .commit(let sha) = scope.source { sha } else { nil } }

  // MARK: Loading

  /// Reads the changes, keeping what is on screen until the new answer is in.
  func load(_ connection: Connection?, turn: Turn?) {
    guard let connection else { return }
    self.connection = connection
    self.turn = turn
    loading?.cancel()
    generation += 1
    let generation = generation
    pending = []
    workers = 0
    isRefreshing = true
    if files.isEmpty, phase != .ready { phase = .loading }
    loading = Task {
      defer { if generation == self.generation { isRefreshing = false } }
      do {
        if scope.source.isTurn {
          try await loadTurn(connection, generation)
        } else {
          try await loadGit(connection, generation)
        }
      } catch {
        guard generation == self.generation, !Task.isCancelled else { return }
        phase = .failed(error.localizedDescription)
        files = []
        revision += 1
      }
    }
  }

  private func loadTurn(_ connection: Connection, _ generation: Int) async throws {
    let thread: String
    let number: Int
    switch scope.source {
    case .turn(let named, let n): (thread, number) = (named, n)
    default:
      guard let turn, let open = scope.thread else {
        replace([])
        phase = .ready
        return
      }
      (thread, number) = (open, turn.number)
    }
    let patches = try await connection.turnPatches(thread: thread, turn: number, ignoreWhitespace: DiffOptions.shared.ignoreWhitespace)
    var parts = [(folder: "", diff: patches.own)]
    let all = patches.repositories.map { Repository(name: $0.name, path: $0.folder) }
    var chosen = patches.repositories.filter { !$0.diff.isEmpty }
    if let repository, all.contains(repository) {
      chosen = chosen.filter { $0.folder == repository.path }
      parts = []
    }
    parts += chosen.map { (folder: $0.folder, diff: $0.diff) }
    let painted = await Self.paint(parts)
    guard generation == self.generation else { return }
    repositories = all
    replace(painted)
    phase = .ready
  }

  private func loadGit(_ connection: Connection, _ generation: Int) async throws {
    let preview = try await connection.preview(
      folder: folder, kind: kind, base: base, commit: commit, ignoreWhitespace: DiffOptions.shared.ignoreWhitespace)
    guard generation == self.generation else { return }
    comparison = preview.comparison
    guard let stats = preview.stats else {
      // A server that sends the patches along.
      let painted = await Self.paint([(folder: "", diff: preview.diff)])
      guard generation == self.generation else { return }
      replace(painted)
      phase = .ready
      return
    }
    let ordered = Patch.reviewOrder(stats, path: \.path)
    var known: [String: DiffFile] = [:]
    for file in files { known[file.path] = file }
    let next = ordered.map { stat -> DiffFile in
      guard var file = known[stat.path], file.state == .ready else { return stat.placeholder }
      file.additions = stat.additions
      file.deletions = stat.deletions
      return file
    }
    replace(next)
    phase = .ready
    pending = ordered
    pump()
  }

  /// Parses and colours patches away from the main thread.
  @concurrent nonisolated private static func paint(_ parts: [(folder: String, diff: String)]) async -> [DiffFile] {
    let patches = parts.flatMap { part in
      Patch.parse(part.diff).map { patch in
        var patch = patch
        if !part.folder.isEmpty {
          patch.path = "\(part.folder)/\(patch.path)"
          patch.oldPath = patch.oldPath.map { "\(part.folder)/\($0)" }
        }
        return patch
      }
    }
    return Patch.reviewOrder(patches, path: \.path).map(DiffFile.painted)
  }

  private func replace(_ next: [DiffFile]) {
    guard next != files else { return }
    // Unfolded lines came from the old version of a file that changed.
    for file in files where !reveals.isEmpty {
      if let new = next.first(where: { $0.path == file.path }), new.patch != file.patch { reveals[file.path] = nil }
    }
    if DiffOptions.shared.startsFolded {
      let known = Set(files.map(\.path))
      folded.formUnion(next.map(\.path).filter { !known.contains($0) && !opened.contains($0) })
    }
    files = next
    revision += 1
  }

  /// Files on screen are read first.
  func want(_ path: String) {
    guard !pending.isEmpty, !wanted.contains(path) else { return }
    wanted = Array((wanted + [path]).suffix(8))
    pump()
  }

  /// The rest, as when searching all of them.
  func wantAll() {
    wanted = pending.map(\.path)
    pump()
  }

  var isComplete: Bool { pending.isEmpty && workers == 0 }

  private func take() -> FileStat? {
    if let index = pending.firstIndex(where: { wanted.contains($0.path) }) { return pending.remove(at: index) }
    // Very long lists are read as they are scrolled to.
    guard let first = pending.first, files.firstIndex(where: { $0.path == first.path }) ?? 0 < 100 else { return nil }
    return pending.removeFirst()
  }

  private func pump() {
    guard let connection else { return }
    let generation = generation
    while workers < 4, !pending.isEmpty {
      workers += 1
      Task {
        defer { if generation == self.generation { workers -= 1 } }
        while generation == self.generation, let stat = take() { await read(stat, connection, generation) }
      }
    }
  }

  private func read(_ stat: FileStat, _ connection: Connection, _ generation: Int) async {
    var file: DiffFile
    do {
      let preview = try await connection.preview(
        folder: folder, kind: kind, base: base, commit: commit, ignoreWhitespace: DiffOptions.shared.ignoreWhitespace, file: stat,
        mergeBase: comparison.mergeBase)
      file = await Self.paint([(folder: "", diff: preview.diff)]).first { $0.path == stat.path } ?? DiffFile(patch: stat.placeholder.patch)
    } catch {
      file = stat.placeholder
      file.state = .failed(error.localizedDescription)
    }
    guard generation == self.generation, let index = files.firstIndex(where: { $0.path == stat.path }) else { return }
    file.additions = stat.additions
    file.deletions = stat.deletions
    if files[index].patch == file.patch, files[index].state == file.state { return }
    files[index] = file
    reveals[file.path] = nil
    revision += 1
  }

  func retry(_ path: String) {
    guard let index = files.firstIndex(where: { $0.path == path }), let connection else { return }
    guard !scope.source.isTurn else { return load(connection, turn: turn) }
    let file = files[index]
    pending.insert(
      FileStat([
        "path": .string(file.path), "previousPath": JSON(file.patch.oldPath), "changeType": .string(file.patch.changeType),
        "additions": .number(Double(file.additions)), "deletions": .number(Double(file.deletions)),
      ])!, at: 0)
    files[index].state = .loading
    revision += 1
    wanted.append(path)
    pump()
  }

  // MARK: Unchanged lines

  /// Turn diffs have no way to read the file as it was then.
  var canExpand: Bool { !scope.source.isTurn }

  enum Direction { case up, down, all }

  /// Unfolds lines of one gap, reading the file first when needed.
  func expand(_ path: String, gap: Int, _ direction: Direction) async {
    guard let index = files.firstIndex(where: { $0.path == path }), let connection else { return }
    if files[index].contents == nil {
      let file = files[index]
      do {
        let text = try await connection.contents(folder: folder, comparison: comparison, file: file.patch)
        let contents = await Self.lines(text, path: path)
        guard let now = files.firstIndex(where: { $0.path == path }), files[now].patch == file.patch else { return }
        files[now].contents = contents
      } catch {
        guard let now = files.firstIndex(where: { $0.path == path }) else { return }
        files[now].state = .failed(error.localizedDescription)
        revision += 1
        return
      }
    }
    var reveal = reveals[path]?[gap] ?? Reveal()
    switch direction {
    // Up shows the lines just above the change below the gap.
    case .up: reveal.bottom += Reveal.step
    case .down: reveal.top += Reveal.step
    case .all: reveal.top = .max / 4
    }
    reveals[path, default: [:]][gap] = reveal
    revision += 1
  }

  @concurrent nonisolated private static func lines(_ text: String, path: String) async -> DiffFile.Contents {
    var lines = TextLines.split(text)
    if lines.last == "" { lines.removeLast() }
    let tokens = Syntax.Language.of(path: path).map { Syntax.tokens(lines: lines, $0) } ?? []
    return DiffFile.Contents(new: lines, tokens: tokens)
  }

  // MARK: Folding

  func toggleFold(_ path: String) {
    folded.formSymmetricDifference([path])
    if !folded.contains(path) { opened.insert(path) }
    revision += 1
  }

  func unfold(_ path: String) {
    opened.insert(path)
    if folded.remove(path) != nil { revision += 1 }
  }

  func foldAll(_ fold: Bool) {
    folded = fold ? Set(files.map(\.path)) : []
    opened = fold ? [] : Set(files.map(\.path))
    revision += 1
  }

  // MARK: Choices

  func setBase(_ next: String?) {
    guard next != base else { return }
    base = next
    commits = nil
    files = []
    phase = .loading
    revision += 1
    load(connection, turn: turn)
  }

  func setRepository(_ next: Repository?) {
    guard next != repository else { return }
    repository = next
    commits = nil
    branches = nil
    files = []
    reveals = [:]
    phase = .loading
    revision += 1
    load(connection, turn: turn)
  }

  func loadRepositories(_ connection: Connection?, projectId: String, worktree: String?) async {
    guard !scope.source.isTurn, let found = try? await connection?.repositories(projectId: projectId, worktree: worktree) else { return }
    let others = found.filter { $0.path != scope.folder }
    if others != repositories { repositories = others }
    preferRepository()
  }

  func folderIs(repository: Bool) {
    isRepository = repository
    preferRepository()
  }

  /// A folder that only holds repositories has no changes of its own, so T3 starts on the first of them.
  private func preferRepository() {
    if !isRepository, repository == nil, !scope.source.isTurn, let first = repositories.first { setRepository(first) }
  }

  func loadCommits(_ connection: Connection?) async {
    guard let result = try? await connection?.commits(folder: folder, base: base) else { return }
    commits = result.commits
    hasMoreCommits = result.truncated
  }

  func loadBranches(_ connection: Connection?) async {
    branches = try? await connection?.branches(folder: folder)
  }
}

/// Lines as editors count them: `\n`, `\r\n` and a lone `\r` end one.
nonisolated enum TextLines {
  static func split(_ text: String) -> [String] {
    var lines: [String] = []
    let bytes = text.utf8
    var start = bytes.startIndex
    var index = start
    while index < bytes.endIndex {
      let byte = bytes[index]
      guard byte == 10 || byte == 13 else {
        bytes.formIndex(after: &index)
        continue
      }
      lines.append(String(Substring(bytes[start..<index])))
      bytes.formIndex(after: &index)
      if byte == 13, index < bytes.endIndex, bytes[index] == 10 { bytes.formIndex(after: &index) }
      start = index
    }
    lines.append(String(Substring(bytes[start..<bytes.endIndex])))
    return lines
  }
}
