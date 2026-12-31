import Foundation
import O2Core
import T3Kit

/// Which changes are shown, as the value of a changes tab.
nonisolated enum ChangeSource: Equatable, Hashable, Sendable {
  case branch(base: String?)
  case uncommitted
  case latestTurn
  case turn(thread: String, number: Int)
  case commit(String)

  init(_ value: String) {
    let parts = value.split(separator: " ", maxSplits: 1).map(String.init)
    switch parts.first {
    case "uncommitted": self = .uncommitted
    case "latest": self = .latestTurn
    case "commit" where parts.count > 1: self = .commit(parts[1])
    case "branch": self = .branch(base: parts.count > 1 ? parts[1] : nil)
    case let thread?:
      if parts.count > 1, let number = Int(parts[1]), number > 0 { self = .turn(thread: thread, number: number) } else { self = .branch(base: nil) }
    case nil: self = .branch(base: nil)
    }
  }

  var value: String {
    switch self {
    case .branch(nil): ""
    case .branch(let base?): "branch \(base)"
    case .uncommitted: "uncommitted"
    case .latestTurn: "latest"
    case .turn(let thread, let number): "\(thread) \(number)"
    case .commit(let sha): "commit \(sha)"
    }
  }

  var isTurn: Bool {
    switch self {
    case .turn, .latestTurn: true
    default: false
    }
  }
}

/// A turn whose changes can be shown.
struct Turn: Identifiable, Equatable {
  var id: String
  var number: Int
  var completedAt: Date?

  /// Newest first. Turns still running, waiting or undone have nothing to show.
  static func list(_ runs: [String: Run]) -> [Turn] {
    runs.values.filter { !$0.isActive && $0.status != "rolled_back" && $0.completedAt != nil && $0.ordinal >= 1 }
      .sorted { $0.ordinal > $1.ordinal }
      .map { Turn(id: $0.id, number: Int($0.ordinal), completedAt: $0.completedAt) }
  }
}

struct Repository: Identifiable, Equatable {
  var name: String
  var path: String
  var id: String { path }
}

struct Commit: Identifiable, Equatable {
  var sha: String
  var subject: String
  var date: Date?
  var id: String { sha }
}

/// What a git comparison was made of, needed to read both versions of a file.
nonisolated struct Comparison: Equatable, Sendable {
  var kind: String
  var base: String?
  var head: String?
  var mergeBase: String?
}

/// A file the server listed before sending its patch.
nonisolated struct FileStat: Equatable, Sendable {
  var path: String
  var previousPath: String?
  var changeType: String
  var additions: Int
  var deletions: Int

  init?(_ json: JSON) {
    guard let path = json["path"]?.string else { return nil }
    self.path = path
    previousPath = json["previousPath"]?.string
    changeType = json["changeType"]?.string ?? (previousPath == nil ? "change" : "rename-changed")
    additions = json["additions"]?.int ?? 0
    deletions = json["deletions"]?.int ?? 0
  }

  /// Stands in until the patch arrives.
  var placeholder: DiffFile {
    var patch = PatchFile(path: path)
    patch.oldPath = previousPath
    patch.change = changeType == "new" ? .added : changeType == "deleted" ? .deleted : changeType.hasPrefix("rename") ? .renamed : .modified
    var file = DiffFile(patch: patch)
    file.state = .loading
    file.additions = additions
    file.deletions = deletions
    return file
  }
}

extension PatchFile {
  /// T3's name for what happened to the file.
  nonisolated var changeType: String {
    switch change {
    case .added: "new"
    case .deleted: "deleted"
    case .renamed: hunks.isEmpty ? "rename-pure" : "rename-changed"
    case .modified: "change"
    }
  }
}

/// The calls behind the changes view (packages/contracts/src/review.ts).
extension Connection {
  struct Preview {
    var comparison: Comparison
    var diff: String
    var stats: [FileStat]?
  }

  /// `kind` is `working-tree`, `branch-range` or `commit`.
  func preview(folder: String, kind: String, base: String?, commit: String?, ignoreWhitespace: Bool, file: FileStat? = nil, mergeBase: String? = nil) async throws -> Preview {
    var request: [String: JSON] = ["cwd": .string(folder), "ignoreWhitespace": .bool(ignoreWhitespace)]
    if let base { request["baseRef"] = .string(base) }
    if let commit { request["commitSha"] = .string(commit) }
    if let file {
      request["file"] = .object([
        "path": .string(file.path), "previousPath": JSON(file.previousPath), "sourceKind": .string(kind), "changeType": .string(file.changeType),
      ])
      if let mergeBase { request["mergeBase"] = .string(mergeBase) }
    } else {
      request["metadataOnly"] = true
    }
    let reply = try await call("review.getDiffPreview", .object(request))
    let sources = reply["sources"]?.array ?? []
    guard let source = sources.first(where: { $0["kind"]?.string == kind }) ?? (commit == nil ? nil : sources.first) else {
      // A branch without a base has nothing to compare with.
      return Preview(comparison: Comparison(kind: kind), diff: "", stats: [])
    }
    let deferred = source["patchesDeferred"]?.bool == true
    return Preview(
      comparison: Comparison(
        kind: source["kind"]?.string ?? kind, base: source["baseRef"]?.string, head: source["headRef"]?.string, mergeBase: source["mergeBase"]?.string),
      diff: source["diff"]?.string ?? "",
      stats: deferred ? (source["files"]?.array ?? []).compactMap(FileStat.init) : nil)
  }

  func contents(folder: String, comparison: Comparison, file: PatchFile) async throws -> String {
    let reply = try await call(
      "review.getDiffFileContents",
      [
        "cwd": .string(folder), "sourceKind": .string(comparison.kind), "changeType": .string(file.changeType), "baseRef": JSON(comparison.base),
        "headRef": JSON(comparison.head), "oldPath": .string(file.oldPath ?? file.path), "newPath": .string(file.path),
      ])
    return reply["newContents"]?.string ?? ""
  }

  func commits(folder: String, base: String?) async throws -> (commits: [Commit], truncated: Bool) {
    var request: [String: JSON] = ["cwd": .string(folder)]
    if let base { request["baseRef"] = .string(base) }
    let reply = try await call("review.getBranchCommits", .object(request))
    let commits = (reply["commits"]?.array ?? []).compactMap { commit in
      commit["sha"]?.string.map { Commit(sha: $0, subject: commit["subject"]?.string ?? "", date: commit["committedAt"]?.date) }
    }
    return (commits, reply["truncated"]?.bool == true)
  }

  func branches(folder: String) async throws -> [String] {
    let reply = try await call("vcs.listRefs", ["cwd": .string(folder), "limit": 100, "includeMatchingRemoteRefs": true])
    return (reply["refs"]?.array ?? []).compactMap { $0["name"]?.string }
  }

  /// A turn's patches: the folder's own, and those of repositories inside it.
  func turnPatches(thread: String, turn: Int, ignoreWhitespace: Bool) async throws -> (own: String, repositories: [(name: String, folder: String, diff: String)]) {
    let reply = try await call(
      "orchestration.getTurnDiff",
      [
        "threadId": .string(thread), "fromTurnCount": .number(Double(turn - 1)), "toTurnCount": .number(Double(turn)),
        "ignoreWhitespace": .bool(ignoreWhitespace),
      ])
    let repositories = (reply["repositories"]?.array ?? []).map {
      (name: $0["name"]?.string ?? "Repository", folder: $0["relativePath"]?.string ?? "", diff: $0["diff"]?.string ?? "")
    }
    return (reply["diff"]?.string ?? "", repositories)
  }

  /// The git repositories of a thread besides its own folder: its task folder's, or the project's tracked folders.
  func repositories(projectId: String, worktree: String?) async throws -> [Repository] {
    if let worktree {
      let reply = try await call("workspace.taskFolder", ["worktreePath": .string(worktree)])
      return (reply["taskFolder"]?["repositories"]?.array ?? []).compactMap { item in
        item["worktreePath"]?.string.map { Repository(name: item["name"]?.string ?? $0, path: $0) }
      }
    }
    let reply = try await call("workspace.listFolders", ["projectId": .string(projectId)])
    return (reply["folders"]?.array ?? []).compactMap { item in
      guard item["state"]?.string == "git", let path = item["path"]?.string else { return nil }
      return Repository(name: item["name"]?.string ?? path, path: path)
    }
  }
}
