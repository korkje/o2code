import T3Kit

/// What a folder's repository is up to, as `subscribeVcsStatus` tells it.
struct Repo: Equatable {
  struct File: Equatable, Identifiable {
    var path: String
    var added: Int
    var removed: Int
    var id: String { path }
  }

  struct PullRequest: Equatable {
    var number: Int
    var title: String
    var url: String
    var state: String
    var isOpen: Bool { state == "open" }
  }

  var isRepo = true
  var hasPrimaryRemote = false
  var isDefaultRef = false
  /// Nil on a detached HEAD.
  var branch: String?
  var hasChanges = false
  /// Uncommitted lines in all.
  var added = 0
  var removed = 0
  /// Empty unless the files were asked for.
  var files: [File] = []
  var hasUpstream = false
  var ahead = 0
  var behind = 0
  var aheadOfDefault: Int?
  var pr: PullRequest?
  /// The kind of host behind the primary remote, such as `github` or `gitlab`.
  var host: String?

  var isDiverged: Bool { ahead > 0 && behind > 0 }
  var terms: Terms { Terms(host: host) }
}

extension Repo {
  init(local: JSON, remote: JSON?) {
    isRepo = local["isRepo"]?.bool ?? false
    hasPrimaryRemote = local["hasPrimaryRemote"]?.bool ?? false
    isDefaultRef = local["isDefaultRef"]?.bool ?? false
    branch = local["refName"]?.string
    hasChanges = local["hasWorkingTreeChanges"]?.bool ?? false
    added = local["workingTree"]?["insertions"]?.int ?? 0
    removed = local["workingTree"]?["deletions"]?.int ?? 0
    files = (local["workingTree"]?["files"]?.array ?? []).compactMap { file in
      file["path"]?.string.map { File(path: $0, added: file["insertions"]?.int ?? 0, removed: file["deletions"]?.int ?? 0) }
    }
    host = local["sourceControlProvider"]?["kind"]?.string
    // Until the remote part arrives, nothing is ahead or behind.
    hasUpstream = remote?["hasUpstream"]?.bool ?? false
    ahead = remote?["aheadCount"]?.int ?? 0
    behind = remote?["behindCount"]?.int ?? 0
    aheadOfDefault = remote?["aheadOfDefaultCount"]?.int
    if let pr = remote?["pr"], let number = pr["number"]?.int {
      self.pr = PullRequest(number: number, title: pr["title"]?.string ?? "", url: pr["url"]?.string ?? "", state: pr["state"]?.string ?? "")
    }
  }

  /// The status stream sends the local and the remote half separately.
  struct Stream {
    private var local: JSON?
    private var remote: JSON?

    mutating func apply(_ event: JSON) -> Repo? {
      switch event["_tag"]?.string {
      case "snapshot":
        local = event["local"]
        remote = event["remote"]
      case "localUpdated": local = event["local"]
      case "remoteUpdated": remote = event["remote"]
      default: break
      }
      return local.map { Repo(local: $0, remote: remote) }
    }
  }
}

/// What the host calls a change request.
struct Terms: Equatable {
  var short = "PR"
  var long = "pull request"

  init(host: String? = nil) {
    if host == "gitlab" { (short, long) = ("MR", "merge request") }
  }
}
