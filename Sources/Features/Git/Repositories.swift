import Foundation
import O2Core
import Observation
import SwiftUI
import T3Kit

/// T3's rules for a project with several repositories (threadRepositories.ts).

/// One repository a thread shows Git state and actions for. `path` names the repository itself,
/// `cwd` the folder Git runs in, which differs in a thread's own worktrees.
struct RepositorySection: Equatable, Identifiable {
  enum Origin: Equatable { case pinned, changed, worktree }
  var path: String
  var name: String
  var cwd: String
  var origin: Origin
  var id: String { path }
}

/// The folder a worktree thread of such a project works in, with a worktree of each repository.
struct TaskFolder {
  var root: String
  var projectRoot: String?
  var repositories: [TrackedRepository]
}

struct TrackedRepository: Equatable, Identifiable {
  var path: String
  var name: String
  var cwd: String
  var id: String { path }
}

enum Repositories {
  static let visibleCount = 4

  /// The repositories a thread changed, most recently changed first.
  static func changed(_ projection: JSON) -> [TrackedRepository] {
    let scopes = (projection["checkpointScopes"]?.array ?? []).compactMap { scope -> (id: String, repository: TrackedRepository)? in
      guard let id = scope["id"]?.string, let path = scope["repositoryPath"]?.string, let cwd = scope["cwd"]?.string else { return nil }
      return (id, TrackedRepository(path: path, name: scope["label"]?.string ?? URL(filePath: cwd).lastPathComponent, cwd: cwd))
    }
    var latest: [String: Int] = [:]
    for checkpoint in projection["checkpoints"]?.array ?? [] {
      guard checkpoint["runId"]?.string != nil, let scope = checkpoint["scopeId"]?.string,
        let ordinal = checkpoint["ordinalWithinScope"]?.int
      else { continue }
      latest[scope] = max(latest[scope] ?? -1, ordinal)
    }
    return scopes
      .sorted { ($0.repository.name.localizedLowercase, $0.repository.path) < ($1.repository.name.localizedLowercase, $1.repository.path) }
      .enumerated()
      .sorted { (latest[$1.element.id] ?? -1, $0.offset) < (latest[$0.element.id] ?? -1, $1.offset) }
      .map(\.element.repository)
  }

  /// Pins first, then what the thread changed; a thread with its own worktrees lists those instead.
  static func sections(
    changed: [TrackedRepository], pinned: [TrackedRepository], threadCwd: String?, taskFolder: TaskFolder?,
    reachesTracked: Bool
  ) -> [RepositorySection] {
    if let taskFolder {
      let known = Dictionary(taskFolder.repositories.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
      var order = changed.map(\.path).filter { known[$0] != nil }
      order += taskFolder.repositories.map(\.path).filter { !order.contains($0) }
      let worktrees = order.compactMap { known[$0] }.map { RepositorySection(path: $0.path, name: $0.name, cwd: $0.cwd, origin: .worktree) }
      let inside = changed.filter { known[$0.path] == nil && $0.cwd.hasPrefix(taskFolder.root + "/") }
      return worktrees + inside.map { RepositorySection(path: $0.path, name: $0.name, cwd: $0.cwd, origin: .changed) }
    }
    var seen = Set([threadCwd].compactMap(\.self))
    let pins = reachesTracked ? pinned.map { RepositorySection(path: $0.path, name: $0.name, cwd: $0.path, origin: .pinned) } : []
    let others = changed.map { RepositorySection(path: $0.path, name: $0.name, cwd: $0.cwd, origin: .changed) }
    return (pins + others).filter { seen.insert($0.path).inserted }
  }

  /// Tracked Git folders that are not the thread's own and not listed yet.
  static func pinnable(_ folders: JSON, sections: [RepositorySection], threadCwd: String?) -> [TrackedRepository] {
    let shown = Set(sections.map(\.path))
    return (folders["folders"]?.array ?? []).compactMap { folder in
      guard folder["state"]?.string == "git", let path = folder["path"]?.string, path != threadCwd, !shown.contains(path) else { return nil }
      return TrackedRepository(path: path, name: folder["name"]?.string ?? URL(filePath: path).lastPathComponent, cwd: path)
    }
  }

  /// Tracked Git folders a thread's own worktree folder can still get one of.
  static func addable(_ folders: JSON, taskFolder: TaskFolder) -> [TrackedRepository] {
    let present = Set(taskFolder.repositories.map(\.path))
    return pinnable(folders, sections: [], threadCwd: taskFolder.projectRoot).filter { !present.contains($0.path) }
  }

  static func taskFolder(_ result: JSON) -> TaskFolder? {
    guard let folder = result["taskFolder"], let root = folder["root"]?.string else { return nil }
    let repositories = (folder["repositories"]?.array ?? []).compactMap { repository -> TrackedRepository? in
      guard let path = repository["repositoryPath"]?.string, let cwd = repository["worktreePath"]?.string else { return nil }
      return TrackedRepository(path: path, name: repository["name"]?.string ?? URL(filePath: path).lastPathComponent, cwd: cwd)
    }
    return TaskFolder(root: root, projectRoot: folder["projectRoot"]?.string, repositories: repositories)
  }
}

/// The other repositories of the thread, each with its own status and actions.
struct RepositoryRows: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  private struct Found: Equatable {
    var folders: JSON = .null
    var taskFolder: JSON = .null
    var projection: JSON = .null
  }

  private struct Request: Hashable {
    var thread: Ref
    var connection: ObjectIdentifier?
    var worktree: String?
    /// Checkpoints appear when a turn ends.
    var isRunning: Bool
    var reload: Int
  }

  @State private var found: [Ref: Found] = [:]
  @State private var showsAll = false
  @State private var open: Set<String> = []
  @State private var reload = 0

  var body: some View {
    let connection = model.server(thread.serverId)?.connection
    let here = found[thread.ref] ?? Found()
    let folders = (here.folders["folders"]?.array ?? []).filter { $0["state"]?.string == "git" }
    let task = Repositories.taskFolder(here.taskFolder)
    let pinned = pinnedPaths.compactMap { path in
      folders.first { $0["path"]?.string == path }.map { TrackedRepository(path: path, name: $0["name"]?.string ?? path, cwd: path) }
    }
    let sections = Repositories.sections(
      changed: Repositories.changed(here.projection), pinned: pinned, threadCwd: model.folder, taskFolder: task,
      reachesTracked: thread.worktree == nil ? !folders.isEmpty : task != nil)
    let pinnable = thread.worktree == nil
      ? Repositories.pinnable(here.folders, sections: sections, threadCwd: model.folder)
      : task.map { Repositories.addable(here.folders, taskFolder: $0) } ?? []
    VStack(alignment: .leading, spacing: 2) {
      ForEach(showsAll ? sections : Array(sections.prefix(Repositories.visibleCount))) { section in
        RepositoryRow(
          section: section, place: place(section), isOpen: open.contains(section.path),
          toggle: { withAnimation(Motion.fold) { open.formSymmetricDifference([section.path]) } },
          remove: section.origin == .pinned ? { setPins(pinnedPaths.filter { $0 != section.path }) } : nil)
      }
      if !showsAll && sections.count > Repositories.visibleCount {
        Button("Show \(sections.count - Repositories.visibleCount) More") { withAnimation(Motion.fold) { showsAll = true } }
      }
      if !pinnable.isEmpty {
        Menu {
          ForEach(pinnable) { repository in
            Button(repository.name) {
              if thread.worktree == nil { setPins(pinnedPaths + [repository.path]) } else { add(repository.path) }
            }
          }
        } label: {
          Label("Other Repositories…", systemImage: "folder.badge.plus").frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuIndicator(.hidden)
      }
    }
    .task(id: Request(
      thread: thread.ref, connection: connection.map(ObjectIdentifier.init), worktree: thread.worktree,
      isRunning: thread.status == .working, reload: reload)
    ) {
      guard let connection, model.project(thread.projectRef)?.isScratch != true else { return }
      await load(connection)
    }
  }

  private func add(_ repository: String) {
    guard let connection = model.server(thread.serverId)?.connection else { return }
    Task {
      do {
        _ = try await connection.call(
          "workspace.addTaskFolderRepository", ["threadId": .string(thread.id), "repositoryPath": .string(repository)])
        reload += 1
      } catch {
        model.problem = "Couldn’t add the repository. \(Failures.describe(error))"
      }
    }
  }

  private var pinsKey: String { "git.repositories.\(thread.serverId) \(thread.id)" }
  private var pinnedPaths: [String] {
    GitCenter.shared.pins[thread.ref] ?? (AppModel.isStudio ? [] : UserDefaults.standard.stringArray(forKey: pinsKey) ?? [])
  }

  private func setPins(_ paths: [String]) {
    GitCenter.shared.pins[thread.ref] = paths
    if !AppModel.isStudio { UserDefaults.standard.set(paths, forKey: pinsKey) }
  }

  private func place(_ section: RepositorySection) -> Place {
    Place(
      checkout: Checkout(server: thread.serverId, folder: section.cwd), threadId: thread.id, projectId: thread.projectId,
      isThreadFolder: false)
  }

  private func load(_ connection: Connection) async {
    var next = found[thread.ref] ?? Found()
    next.folders = (try? await connection.call("workspace.listFolders", ["projectId": .string(thread.projectId)])) ?? .null
    if let worktree = thread.worktree {
      next.taskFolder = (try? await connection.call("workspace.taskFolder", ["worktreePath": .string(worktree)])) ?? .null
    } else {
      next.taskFolder = .null
    }
    if Task.isCancelled { return }
    found[thread.ref] = next
    // Only a project with repositories inside it has any a turn could have changed.
    if next.folders["folders"]?.array?.isEmpty == false || Repositories.taskFolder(next.taskFolder) != nil {
      // The app's thread model keeps no checkpoints.
      next.projection = await connection.projection(of: thread.id)
      if !Task.isCancelled { found[thread.ref] = next }
    }
  }
}

/// One repository, folded to its name, branch and changes.
private struct RepositoryRow: View {
  @Environment(AppModel.self) private var model
  let section: RepositorySection
  let place: Place
  let isOpen: Bool
  let toggle: () -> Void
  let remove: (() -> Void)?

  @State private var watch = RepoWatch()

  var body: some View {
    let repo = watch.repo(at: place)
    let connection = model.server(place.checkout.server)?.connection
    VStack(alignment: .leading, spacing: 2) {
      Button(action: toggle) {
        HStack(spacing: 6) {
          Label {
            VStack(alignment: .leading, spacing: 0) {
              Text(section.name).lineLimit(1)
              Text(summary(repo)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
          } icon: {
            Image(systemName: "chevron.right").imageScale(.small).rotationEffect(.degrees(isOpen ? 90 : 0))
          }
          Spacer(minLength: 4)
          if let repo, repo.hasChanges {
            Counts(added: repo.added, removed: repo.removed)
          }
        }
        .contentShape(.rect)
      }
      .help(section.cwd)
      .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
      .contextMenu {
        if let remove { Button("Remove from This Thread", action: remove) }
        Button("Copy Path") { Clipboard.copy(section.cwd) }
      }
      if isOpen {
        VStack(alignment: .leading, spacing: 2) {
          ActionControl(place: place, repo: repo, problem: watch.problem)
          if let remove {
            Button("Remove from This Thread", systemImage: "minus.circle", action: remove)
          }
        }
        .padding(.leading, 20)
      }
    }
    .task(id: Followed(place.checkout, connection, more: isOpen ? 1 : 0)) {
      guard let connection else { return }
      await watch.follow(connection, place.checkout, remote: isOpen)
    }
  }

  private func summary(_ repo: Repo?) -> String {
    guard let repo else { return watch.problem == nil ? "Checking…" : "Status unavailable" }
    if !repo.isRepo { return "Not a Git repository" }
    let branch = repo.branch ?? "Detached HEAD"
    return repo.pr.map { "\(branch) · #\($0.number)" } ?? branch
  }
}
