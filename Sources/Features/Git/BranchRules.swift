import Foundation
import T3Kit

/// T3's rules for the branch picker (BranchToolbar.logic.ts).

struct Branch: Equatable, Identifiable {
  var name: String
  var isRemote = false
  var remoteName: String?
  var isCurrent = false
  var isDefault = false
  /// Set while some checkout has it, the project folder included.
  var worktree: String?
  var id: String { name }

  init(name: String, isRemote: Bool = false, remoteName: String? = nil, isCurrent: Bool = false, isDefault: Bool = false, worktree: String? = nil) {
    (self.name, self.isRemote, self.remoteName) = (name, isRemote, remoteName)
    (self.isCurrent, self.isDefault, self.worktree) = (isCurrent, isDefault, worktree)
  }

  init?(_ json: JSON) {
    guard let name = json["name"]?.string else { return nil }
    self.init(
      name: name, isRemote: json["isRemote"]?.bool ?? false, remoteName: json["remoteName"]?.string,
      isCurrent: json["current"]?.bool ?? false, isDefault: json["isDefault"]?.bool ?? false, worktree: json["worktreePath"]?.string)
  }

  /// The name a checkout of this gets: a remote branch becomes a local one of the same name.
  var localName: String { isRemote ? Branch.localName(of: name, remote: remoteName) : name }

  // A remote name can itself contain slashes; the known remote name beats guessing at the first one.
  static func localName(of name: String, remote: String?) -> String {
    if let remote, name.hasPrefix(remote + "/") { return String(name.dropFirst(remote.count + 1)) }
    guard let slash = name.firstIndex(of: "/"), slash != name.startIndex, name.index(after: slash) != name.endIndex else { return name }
    return String(name[name.index(after: slash)...])
  }

  /// Later pages can repeat a name; the local branch wins over the remote one.
  static func merged(_ pages: [[Branch]]) -> [Branch] {
    var found: [String: Branch] = [:]
    var names: [String] = []
    for branch in pages.joined() {
      if let previous = found[branch.name] {
        if !branch.isRemote || previous.isRemote { found[branch.name] = branch }
      } else {
        found[branch.name] = branch
        names.append(branch.name)
      }
    }
    return names.compactMap { found[$0] }
  }

  /// Checking out `origin/x` lands on a local `x` when there is one, so that row is left out.
  static func withoutShadowed(_ branches: [Branch]) -> [Branch] {
    let local = Set(branches.filter { !$0.isRemote }.map(\.name))
    return branches.filter { !($0.isRemote && $0.remoteName == "origin" && local.contains(localName(of: $0.name, remote: nil))) }
  }

  /// What is typed, made into a branch name.
  static func newName(_ typed: String) -> String {
    typed.split { " \t\n\r\u{0C}\u{0B}".unicodeScalars.contains($0.unicodeScalars.first!) }.joined(separator: "-")
  }
}

/// Where picking a branch leads.
struct BranchTarget: Equatable {
  /// The folder to switch in.
  var folder: String
  /// The worktree the thread ends up in; nil is the project folder.
  var worktree: String?
  /// The branch is already checked out there.
  var reusesWorktree: Bool
  var staysInCheckout: Bool

  init(folder: String, worktree: String?, reusesWorktree: Bool, staysInCheckout: Bool) {
    (self.folder, self.worktree, self.reusesWorktree, self.staysInCheckout) = (folder, worktree, reusesWorktree, staysInCheckout)
  }

  init(_ branch: Branch, project: String, root: String?, worktree: String?) {
    if let taken = branch.worktree {
      // Until the project's checkout root is known, a checkout containing the project counts as its own.
      let isProject = if let root { Self.same(taken, root) } else { Self.contains(taken, project) }
      let next = isProject ? nil : taken
      self.init(folder: taken, worktree: next, reusesWorktree: true, staysInCheckout: next == worktree)
    } else {
      let next = worktree != nil && branch.isDefault ? nil : worktree
      self.init(folder: next ?? project, worktree: next, reusesWorktree: false, staysInCheckout: next == worktree)
    }
  }

  private static func trimmed(_ path: String) -> String { String(path.reversed().drop { $0 == "/" }.reversed()) }
  private static func same(_ path: String, _ other: String) -> Bool { trimmed(path) == trimmed(other) }
  private static func contains(_ root: String, _ path: String) -> Bool { same(root, path) || path.hasPrefix(trimmed(root) + "/") }

  /// A running turn keeps the folder it started in.
  static func isBlocked(current: String?, next: String?, isRunning: Bool) -> Bool { next != current && isRunning }
  static let blockedReason = "Stop the current turn to switch worktrees."

  /// A listed worktree is kept only when a read in it still finds the branch there.
  static func confirmed(_ listed: Branch, _ fresh: [Branch]?) -> Branch {
    let held = fresh?.contains { $0.name == listed.name && !$0.isRemote && ($0.isCurrent || $0.worktree == listed.worktree) } ?? false
    var branch = listed
    if !held { branch.worktree = nil }
    return branch
  }
}

/// The thread's branch differs from what the project folder has checked out.
enum BranchMismatch {
  static func find(isWorktreeMode: Bool, worktree: String?, thread: String?, current: String?) -> (thread: String, current: String)? {
    guard !isWorktreeMode, worktree == nil, let thread, let current, thread != current else { return nil }
    return (thread, current)
  }
}
