import Foundation
import O2Core
import T3Kit

enum Rules {
  /// A thread can start a move unless one is waiting, under way or done.
  static func canStart(_ departure: Departure?) -> Bool { departure == nil || departure?.state == .failed }

  static func isMovedThread(_ id: String) -> Bool { id.hasPrefix("thread:import:") }

  /// What a thread arrived with limits it until someone there takes it over.
  static func isFenced(_ facts: MoveFacts) -> Bool { facts.linkAccess != nil && facts.linkAccess != "full-access" && !facts.isAdopted }

  static func awaitsAdoption(_ threadId: String, _ facts: MoveFacts) -> Bool { isMovedThread(threadId) && isFenced(facts) }

  /// Why the server would refuse a move the person starts now, in its words. Nil when it would not.
  static func refusal(_ threadId: String, _ facts: MoveFacts) -> String? {
    if facts.isArchived { return "Unarchive the thread to move it." }
    if isFenced(facts) {
      return isMovedThread(threadId)
        ? "This thread arrived over a limited link. Its user here makes it a normal thread before it can move on."
        : "This thread was started over a limited link, so it cannot move to another machine."
    }
    if let state = facts.departure?.state, state != .failed { return "This thread's move is already \(state.rawValue)." }
    if facts.isRunning || facts.isBlocked { return "The thread is running a turn. Stop it, then move it." }
    if facts.hasSubagentWork {
      return "Background subagents are still working in this thread. Move it once they finish, or stop them and move it: it brings their reports and, where it can, the files they changed so far."
    }
    return nil
  }
}

// MARK: - Where to

/// A project on the other machine.
struct ProjectChoice: Identifiable, Equatable {
  var id: String
  var title: String
  var path: String
  /// The same for clones of one repository.
  var repository: String?
}

/// A machine the thread's own server is linked to, and whether the thread can go there.
struct Target: Identifiable, Equatable {
  var environmentId: String
  var label: String
  var projectId: String?
  /// Why it can't go there, or what is still to be chosen.
  var reason: String?
  var needsProject = false
  var choices: [ProjectChoice]?
  var id: String { environmentId }

  var canTake: Bool { reason == nil || needsProject }

  init(environmentId: String, label: String, projectId: String? = nil, reason: String? = nil, needsProject: Bool = false, choices: [ProjectChoice]? = nil) {
    (self.environmentId, self.label, self.projectId) = (environmentId, label, projectId)
    (self.reason, self.needsProject, self.choices) = (reason, needsProject, choices)
  }

  init?(_ json: JSON) {
    guard let id = json["environmentId"]?.string else { return nil }
    environmentId = id
    label = json["label"]?.string ?? "Another machine"
    projectId = json["projectId"]?.string
    reason = json["reason"]?.string
    needsProject = json["projectSelectionRequired"]?.bool == true
    choices = json["projectChoices"]?.array?.compactMap { item in
      item["id"]?.string.map { ProjectChoice(id: $0, title: item["title"]?.string ?? "Untitled", path: item["workspaceRoot"]?.string ?? "") }
    }
  }

  /// The machine a move starts on before the person picks: `preferred` while it can take the
  /// thread, else the only one that can. Several with no preference leave the choice blank.
  static func preselected(_ targets: [Target], preferred: String?) -> Target? {
    let movable = targets.filter(\.canTake)
    return movable.first { $0.environmentId == preferred } ?? (movable.count == 1 ? movable[0] : nil)
  }

  /// The machine an agent's card starts on: the person's pick, else the agent's suggestion.
  static func requested(_ targets: [Target], wanted: String?) -> Target? {
    targets.first { $0.environmentId == wanted && $0.canTake }
  }

  /// The projects to choose from on the other machine, and the one chosen: the person's pick,
  /// else the only clone of the same repository.
  static func projects(choices: [ProjectChoice]?, there: [ProjectChoice], repository: String?, picked: String?) -> (
    candidates: [ProjectChoice], chosen: ProjectChoice?
  ) {
    let candidates = choices.map { named in named + there.filter { project in !named.contains { $0.id == project.id } } } ?? there
    let matches = repository == nil || choices != nil ? [] : there.filter { $0.repository == repository }
    return (candidates, candidates.first { $0.id == picked } ?? (matches.count == 1 ? matches[0] : nil))
  }
}

// MARK: - The agent's request

/// An agent's ask to move its thread (the `handoff_request` turn item).
struct MoveRequest: Equatable {
  var id: String
  var status: String
  /// What the agent suggested.
  var environmentId: String?
  var projectId: String?
  var acceptedLabel: String?

  init?(_ json: JSON) {
    guard json["type"]?.string == "handoff_request", let id = json["id"]?.string else { return nil }
    self.id = id
    status = json["handoffStatus"]?.string ?? ""
    environmentId = json["environmentId"]?.string
    projectId = json["projectId"]?.string
    acceptedLabel = json["acceptedLabel"]?.string
  }
}

// MARK: - Linking and cloning

enum Addresses {
  /// Where the thread's server can try another machine: the addresses that machine reports,
  /// then the one this app uses. A loopback address names whichever machine opens it, so T3
  /// never links through one.
  static func links(reported: [String], paired: URL) -> [String] {
    var seen = Set<String>()
    return (reported + [paired.absoluteString])
      .map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
      .filter { !isLoopback($0) && seen.insert($0).inserted }
  }

  static func isLoopback(_ text: String) -> Bool {
    guard let host = URL(string: text)?.host()?.lowercased() else { return false }
    return host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("127.") || host == "::1"
  }
}

/// Where a clone of the thread's repository lands on the other machine, as T3 works it out
/// (packages/shared/src/cloneUrl.ts and client-runtime's operations/projects.ts).
enum CloneFolder {
  static func destination(base setting: String?, remote: String, likeGhq: Bool) -> String {
    let name = path(remote: remote, likeGhq: likeGhq)
    var base = (setting ?? "").trimmingCharacters(in: .whitespaces)
    if base.isEmpty { base = "~/" }
    // A bare relative setting such as `Desktop/dev` means a folder under home.
    if base != "~" && !["/", "~/", "./", "../"].contains(where: base.hasPrefix) { base = "~/" + base }
    if !base.hasSuffix("/") { base += "/" }
    return name.isEmpty ? base : base + name
  }

  /// The folder below the base: `<repo>`, or `<host>/<owner>/<repo>` like ghq.
  static func path(remote: String, likeGhq: Bool) -> String {
    (likeGhq ? repositoryPath(remote) : nil) ?? name(remote)
  }

  static func name(_ remote: String) -> String {
    let text = remote.trimmingCharacters(in: .whitespaces)
    let isLocal =
      !text.contains("://")
      && (isDrivePath(text) || [".", ".."].contains(text) || ["/", "\\", "~/", "~\\", "./", "../", ".\\", "..\\"].contains(where: text.hasPrefix))
    // Local paths keep both delimiters. SSH remotes keep a literal # in the repository path.
    var clean: Substring
    if isLocal {
      clean = Substring(text)
    } else if scp(text) != nil {
      clean = Substring(withoutScpQuery(text))
    } else {
      let ssh = parse(text)?.scheme == .ssh
      clean = text.prefix { ssh ? $0 != "?" : $0 != "?" && $0 != "#" }
    }
    let scheme = clean.range(of: "://")
    let hasHost =
      (scheme != nil && !clean.lowercased().hasPrefix("file:///")) || clean.prefixMatch(of: /[^\/\\:]+@[^\/\\:]+:/) != nil
    if let scheme { clean = clean[scheme.upperBound...] }
    let segments = clean.split { "/\\:".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    if hasHost && segments.count < 2 { return "" }
    var last = segments.last ?? ""
    // A host and a port, with no repository after them.
    if hasHost && segments.count == 2 && !last.isEmpty && last.allSatisfy(\.isNumber) { return "" }
    if last.hasSuffix(".git") { last.removeLast(4) }
    return last == "." || last == ".." ? "" : last
  }

  /// The `<host>/<owner>/<repo>` folders ghq clones a URL into, or nil for local paths and
  /// anything with a folder that could leave the root.
  static func repositoryPath(_ remote: String) -> String? {
    guard let url = parse(remote) else { return nil }
    var path = url.path
    switch url.scheme {
    case .scp: path = withoutScpQuery(path)
    case .ssh:
      // Git sends # in an ssh:// path and keeps a % that starts no escape as typed.
      path = String(path.prefix { $0 != "?" }).replacing(/%(?![0-9a-fA-F]{2})/, with: "%25")
    case .https: path = String(path.prefix { $0 != "?" && $0 != "#" })
    }
    if url.scheme != .scp {
      guard let decoded = path.removingPercentEncoding else { return nil }
      path = decoded
    }
    var segments = [url.host] + path.split(separator: "/").map(String.init)
    if segments[segments.count - 1].hasSuffix(".git") { segments[segments.count - 1].removeLast(4) }
    let unsafe = /^\.{1,2}$|[\\:*?"<>|\p{Cc}]|[ .]$/
    let device = /^(?:con|prn|aux|nul|conin\$|conout\$|com[0-9¹²³]|lpt[0-9¹²³])(?: *\.| *$)/.ignoresCase()
    guard segments.count >= 2, !segments.contains(where: { $0.isEmpty || $0.contains(unsafe) || $0.contains(device) }) else { return nil }
    return segments.joined(separator: "/")
  }

  private enum Scheme { case ssh, https, scp }

  private static func parse(_ remote: String) -> (scheme: Scheme, host: String, path: String)? {
    let text = remote.trimmingCharacters(in: .whitespaces)
    if isDrivePath(text) { return nil }
    if let match = text.wholeMatch(of: /ssh:\/\/(?:[^\/\s]*@)?(\[[^\]@\/\s]+\]|[^@:\/\s]+)(?::\d+)?\/(.+)/) {
      return (.ssh, String(match.1), String(match.2))
    }
    if let match = text.wholeMatch(of: /https?:\/\/(?:[^\/\s]*@)?(\[[^\]@\/\s]+\]|[^@:\/\s]+)(?::\d+)?\/(.+)/) {
      return (.https, String(match.1), String(match.2))
    }
    return scp(text).map { (.scp, $0.host, $0.path) }
  }

  private static func scp(_ text: String) -> (host: String, path: String)? {
    guard !isDrivePath(text), let match = text.wholeMatch(of: /(?:[^@\/\s]+@)?(\[[^\]@\/\s]+\]|[^:\/\s\[\]]+):(?!\/\/)(.+)/) else { return nil }
    return (String(match.1), String(match.2))
  }

  private static func isDrivePath(_ text: String) -> Bool { text.prefixMatch(of: /[a-zA-Z]:(?:[\/\\]|$)/) != nil }

  /// Git sends SCP paths as typed, so what looks like a pasted query is dropped with care.
  private static func withoutScpQuery(_ path: String) -> String {
    if let query = path.firstMatch(of: /\/\?[^\/?=]+=.*$/) { return String(path[..<query.range.lowerBound]) + "/" }
    if let match = path.prefixMatch(of: /(.*?\.git\/*)\?[^\/?=]+=/.ignoresCase()) { return String(match.1) }
    if let match = path.prefixMatch(of: /(.*?[^\/?])\?(?:ref|branch|view)=/) { return String(match.1) }
    return path.replacing(/\?[^\/]*\/*$/, with: "")
  }

  /// Where the source project sits below its repository root, or "".
  static func subdirectory(root: String?, workspace: String) -> String {
    guard var root, !root.isEmpty else { return "" }
    while root.hasSuffix("/") { root.removeLast() }
    return workspace.hasPrefix(root + "/") ? String(workspace.dropFirst(root.count + 1)) : ""
  }

  /// A login in a remote's address stays on the machine that has it.
  static func withoutCredentials(_ remote: String) -> String {
    let text = String(remote.drop(while: \.isWhitespace))
    if let helper = text.wholeMatch(of: /([a-zA-Z][a-zA-Z0-9+.-]*::)(.*)/) { return helper.1 + withoutCredentials(String(helper.2)) }
    guard let parts = text.wholeMatch(of: /([a-zA-Z][a-zA-Z0-9+.-]*:\/\/)([^\/]*)(.*)/) else { return text }
    let (scheme, authority, path) = (String(parts.1), parts.2, String(parts.3))
    // The last @ before the first slash separates the host.
    let at = authority.lastIndex(of: "@")
    let host = at.map { String(authority[authority.index(after: $0)...]) } ?? String(authority)
    let address = host + path
    // Git reaches only these over SSH, where the user and the query are part of the address.
    guard ["ssh://", "git+ssh://", "ssh+git://"].contains(scheme) else { return scheme + address.replacing(/\?[^#]*/, with: "", maxReplacements: 1) }
    let user = at.map { String(authority[..<$0].prefix { $0 != ":" }) } ?? ""
    return scheme + (user.isEmpty ? "" : user + "@") + address
  }
}
