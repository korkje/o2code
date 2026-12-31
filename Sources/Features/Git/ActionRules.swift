import T3Kit

/// T3's rules for what to do next with a repository (GitActionsControl.logic.ts).

/// What `git.runStackedAction` can do in one go.
enum StackedAction: String, Equatable {
  case commit, push
  case createPR = "create_pr"
  case commitPush = "commit_push"
  case commitPushPR = "commit_push_pr"

  var commits: Bool { self == .commit || self == .commitPush || self == .commitPushPR }
}

/// The one sensible next step.
struct NextStep: Equatable {
  enum Kind: Equatable {
    case run(StackedAction)
    case pull, publish, viewPR
    /// Nothing to press; says why.
    case blocked(String)
  }

  var title: String
  var kind: Kind

  var reason: String? { if case .blocked(let reason) = kind { reason } else { nil } }

  static func resolve(_ repo: Repo?, busy: Bool) -> NextStep {
    if busy { return NextStep(title: "Commit", kind: .blocked("Git action in progress.")) }
    guard let repo else { return NextStep(title: "Commit", kind: .blocked("Git status is unavailable.")) }
    let terms = repo.terms
    let openPR = repo.pr?.isOpen == true
    let isDefault = repo.isDefaultRef
    let pushAndCreate = NextStep(title: "Push & Create \(terms.short)", kind: .run(.createPR))
    let push = NextStep(title: "Push", kind: .run(.push))
    let publish = NextStep(title: "Publish Repository", kind: .publish)
    // Where T3's desktop app says the branch is up to date, its phone app offers the open pull request.
    let upToDate = openPR
      ? NextStep(title: "View \(terms.short)", kind: .viewPR)
      : NextStep(title: "Commit", kind: .blocked("Branch is up to date. No action needed."))

    if repo.branch == nil {
      return NextStep(title: "Commit", kind: .blocked("Create and check out a branch before pushing or opening a \(terms.long)."))
    }
    if repo.hasChanges {
      if repo.behind > 0 || !repo.hasPrimaryRemote { return NextStep(title: "Commit", kind: .run(.commit)) }
      if openPR || isDefault { return NextStep(title: "Commit & Push", kind: .run(.commitPush)) }
      return NextStep(title: "Commit, Push & \(terms.short)", kind: .run(.commitPushPR))
    }
    if !repo.hasUpstream {
      if !repo.hasPrimaryRemote { return publish }
      if repo.ahead == 0 { return openPR ? upToDate : NextStep(title: "Push", kind: .blocked("No local commits to push.")) }
      return openPR || isDefault ? push : pushAndCreate
    }
    if repo.isDiverged {
      return NextStep(title: "Sync Branch", kind: .blocked("Branch has diverged from upstream. Rebase or merge first."))
    }
    if repo.behind > 0 { return NextStep(title: "Pull", kind: .pull) }
    if repo.ahead > 0 {
      if !repo.hasPrimaryRemote { return publish }
      return openPR || isDefault ? push : pushAndCreate
    }
    if openPR { return upToDate }
    if (repo.aheadOfDefault ?? repo.ahead) > 0, !isDefault {
      return repo.hasPrimaryRemote ? NextStep(title: "Create \(terms.short)", kind: .run(.createPR)) : publish
    }
    return upToDate
  }
}

/// The row's menu: the actions by name, each with the reason when it can't be done.
struct MenuAction: Equatable, Identifiable {
  enum ID: String { case commit, push, pr }
  let id: ID
  var title: String
  var kind: NextStep.Kind

  var reason: String? { if case .blocked(let reason) = kind { reason } else { nil } }

  static func all(_ repo: Repo?, busy: Bool) -> [MenuAction] {
    guard let repo else { return [] }
    let terms = repo.terms
    let openPR = repo.pr?.isOpen == true
    let commit = MenuAction(id: .commit, title: "Commit", kind: !busy && repo.hasChanges ? .run(.commit) : .blocked(commitReason(repo, busy)))
    // With no remote at all, pushing and pull requests aren't even offered.
    if !repo.hasPrimaryRemote { return [commit] }

    let canPush = !busy && repo.branch != nil && repo.behind == 0 && repo.ahead > 0
    let push = MenuAction(id: .push, title: "Push", kind: canPush ? .run(.push) : .blocked(pushReason(repo, busy)))
    if openPR { return [commit, push, MenuAction(id: .pr, title: "View \(terms.short)", kind: .viewPR)] }

    let canCreate = !busy && repo.branch != nil && (repo.aheadOfDefault ?? repo.ahead) > 0 && repo.behind == 0
    return [commit, push, MenuAction(id: .pr, title: "Create \(terms.short)", kind: canCreate ? .run(.createPR) : .blocked(createReason(repo, busy)))]
  }

  private static func commitReason(_ repo: Repo, _ busy: Bool) -> String {
    if busy { return "Git action in progress." }
    return repo.hasChanges ? "Commit is currently unavailable." : "Worktree is clean. Make changes before committing."
  }

  private static func pushReason(_ repo: Repo, _ busy: Bool) -> String {
    if busy { return "Git action in progress." }
    if repo.branch == nil { return "Detached HEAD: check out a branch before pushing." }
    if repo.behind > 0 { return "Branch is behind upstream. Pull or rebase before pushing." }
    if repo.ahead == 0 { return "No local commits to push." }
    return "Push is currently unavailable."
  }

  private static func createReason(_ repo: Repo, _ busy: Bool) -> String {
    let terms = repo.terms
    if busy { return "Git action in progress." }
    if repo.branch == nil { return "Detached HEAD: check out a branch before creating a \(terms.long)." }
    if (repo.aheadOfDefault ?? repo.ahead) == 0 { return "No local commits to include in a \(terms.long)." }
    if repo.behind > 0 { return "Branch is behind upstream. Pull or rebase before creating a \(terms.long)." }
    return "Create \(terms.long) is currently unavailable."
  }
}

/// What is asked before an action reaches the default branch.
struct DefaultBranchWarning: Equatable {
  var title: String
  var message: String
  var proceed: String

  static func needed(_ action: StackedAction, onDefaultBranch: Bool) -> Bool { onDefaultBranch && action != .commit }

  init(_ action: StackedAction, branch: String, includesCommit: Bool, terms: Terms) {
    let choice = "You can continue on this branch or create a feature branch and run the same action there."
    switch action {
    case .push, .commitPush, .commit:
      if includesCommit {
        (title, message, proceed) = (
          "Commit & push to default branch?", "This action will commit and push changes on “\(branch)”. \(choice)", "Commit & Push to \(branch)")
      } else {
        (title, message, proceed) = (
          "Push to default branch?", "This action will push local commits on “\(branch)”. \(choice)", "Push to \(branch)")
      }
    case .createPR, .commitPushPR:
      if includesCommit {
        (title, message, proceed) = (
          "Commit, push & create \(terms.short) from default branch?",
          "This action will commit, push, and create a \(terms.long) on “\(branch)”. \(choice)", "Commit, Push & Create \(terms.short)")
      } else {
        (title, message, proceed) = (
          "Push & create \(terms.short) from default branch?",
          "This action will push local commits and create a \(terms.long) on “\(branch)”. \(choice)", "Push & Create \(terms.short)")
      }
    }
  }

  /// The server names a feature branch after the commit it makes, so without one it can't.
  static func noFeatureBranchReason(_ action: StackedAction, hasChanges: Bool, branch: String) -> String? {
    if !hasChanges {
      return "There are no changes to commit, so a feature branch can’t be named. Create a branch yourself or continue on \(branch)."
    }
    if action == .push || action == .createPR {
      return "This action doesn’t commit your changes, so a feature branch can’t be named. Create a branch yourself or continue on \(branch)."
    }
    return nil
  }
}

/// Branch names a thread records.
enum ThreadBranch {
  /// The branch an action made.
  static func created(_ result: JSON) -> String? {
    result["branch"]?["status"]?.string == "created" ? result["branch"]?["name"]?.string : nil
  }

  /// The throwaway name a new worktree starts on.
  static func isTemporary(_ branch: String) -> Bool {
    let name = branch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let uuid = "[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"
    let pattern = "^(?:t3[-/][0-9a-f]{8}|t3code(?:[-/][0-9a-f]{8}|/\(uuid)))$"
    return name.range(of: pattern, options: .regularExpression) != nil
  }
}
