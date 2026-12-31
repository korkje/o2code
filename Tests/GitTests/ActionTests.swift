import Foundation
import T3Kit
import Testing

@testable import Git

/// Cases from T3's GitActionsControl.logic.test.ts and git.test.ts.

private func repo(_ change: (inout Repo) -> Void = { _ in }) -> Repo {
  var repo = Repo()
  (repo.hasPrimaryRemote, repo.hasUpstream, repo.branch) = (true, true, "feature/test")
  change(&repo)
  return repo
}

private func openPR() -> Repo.PullRequest { .init(number: 13, title: "Open PR", url: "https://example.com/pr/13", state: "open") }

private func next(_ repo: Repo?, busy: Bool = false) -> NextStep { NextStep.resolve(repo, busy: busy) }

private func pushReason(_ repo: Repo) -> String? { MenuAction.all(repo, busy: false).first { $0.id == .push }?.reason }

@Suite struct NextStepTests {
  @Test func cleanAheadWithOpenPullRequestPushes() {
    #expect(next(repo { ($0.ahead, $0.pr) = (3, openPR()) }) == NextStep(title: "Push", kind: .run(.push)))
  }

  @Test func offersPullRequestWhenAheadOfDefaultEvenWithLocalChanges() {
    var synced = repo { $0.aheadOfDefault = 1 }
    #expect(next(synced) == NextStep(title: "Create PR", kind: .run(.createPR)))
    #expect(MenuAction.all(synced, busy: false).first { $0.id == .pr }?.kind == .run(.createPR))
    synced.hasChanges = true
    #expect(MenuAction.all(synced, busy: false).first { $0.id == .pr }?.kind == .run(.createPR))
    #expect(pushReason(synced) == "No local commits to push.")
  }

  @Test func commitsAndPushesOnTheDefaultBranch() {
    let main = repo { ($0.branch, $0.hasChanges, $0.isDefaultRef) = ("main", true, true) }
    #expect(next(main) == NextStep(title: "Commit & Push", kind: .run(.commitPush)))
  }

  @Test func onlyCommitsWhenBehindWithOrWithoutOpenPullRequest() {
    var behind = repo { ($0.hasChanges, $0.behind) = (true, 2) }
    let commit = NextStep(title: "Commit", kind: .run(.commit))
    #expect(next(behind) == commit)
    var ahead = behind
    ahead.ahead = 1
    #expect(pushReason(ahead) == "Branch is behind upstream. Pull or rebase before pushing.")
    behind.pr = openPR()
    #expect(next(behind) == commit)
  }

  @Test func pushesAndCreatesWithoutUpstream() {
    #expect(next(repo { ($0.hasUpstream, $0.ahead) = (false, 2) }) == NextStep(title: "Push & Create PR", kind: .run(.createPR)))
  }

  @Test func publishesWithoutRemote() {
    let local = repo { ($0.hasUpstream, $0.ahead, $0.hasPrimaryRemote) = (false, 2, false) }
    #expect(next(local) == NextStep(title: "Publish Repository", kind: .publish))
  }

  @Test func neverPushesWhenTrackingALocalBranchWithoutRemote() {
    var tracking = repo { ($0.hasPrimaryRemote, $0.ahead) = (false, 1) }
    #expect(MenuAction.all(tracking, busy: false).map(\.id) == [.commit])
    var dirty = tracking
    dirty.hasChanges = true
    #expect(next(dirty) == NextStep(title: "Commit", kind: .run(.commit)))
    #expect(next(tracking).kind == .publish)
    (tracking.ahead, tracking.aheadOfDefault) = (0, 1)
    #expect(next(tracking).kind == .publish)
  }

  @Test func saysWhyNothingCanBeDone() {
    #expect(next(repo(), busy: true).reason == "Git action in progress.")
    #expect(next(nil).reason == "Git status is unavailable.")
    #expect(next(repo { $0.branch = nil }).reason == "Create and check out a branch before pushing or opening a pull request.")
    #expect(next(repo()).reason == "Branch is up to date. No action needed.")
    #expect(next(repo { $0.hasUpstream = false }).reason == "No local commits to push.")
    let diverged = next(repo { ($0.ahead, $0.behind) = (1, 1) })
    #expect(diverged.title == "Sync Branch")
    #expect(diverged.reason == "Branch has diverged from upstream. Rebase or merge first.")
  }

  @Test func pullsWhenBehind() {
    #expect(next(repo { $0.behind = 2 }) == NextStep(title: "Pull", kind: .pull))
  }

  /// The phone app's step, where the desktop app only says the branch is up to date.
  @Test func offersTheOpenPullRequest() {
    let synced = repo { $0.pr = openPR() }
    #expect(next(synced) == NextStep(title: "View PR", kind: .viewPR))
    #expect(MenuAction.all(synced, busy: false).map(\.id) == [.commit, .push, .pr])
    let merged = repo { $0.pr = .init(number: 1, title: "Old", url: "https://example.com/pr/1", state: "merged") }
    #expect(next(merged).reason != nil)
  }

  @Test func usesTheHostsWords() {
    #expect(next(repo { ($0.aheadOfDefault, $0.host) = (1, "gitlab") }).title == "Create MR")
    #expect(next(repo { ($0.aheadOfDefault, $0.host) = (1, "github") }).title == "Create PR")
  }

  @Test func menuSaysWhyEachActionIsOff() {
    let detached = MenuAction.all(repo { $0.branch = nil }, busy: false).compactMap(\.reason)
    #expect(detached == [
      "Worktree is clean. Make changes before committing.", "Detached HEAD: check out a branch before pushing.",
      "Detached HEAD: check out a branch before creating a pull request.",
    ])
  }
}

@Suite struct DefaultBranchTests {
  @Test func asksBeforeAnythingThatPushes() {
    #expect(!DefaultBranchWarning.needed(.commit, onDefaultBranch: true))
    for action in [StackedAction.push, .createPR, .commitPush, .commitPushPR] {
      #expect(DefaultBranchWarning.needed(action, onDefaultBranch: true))
    }
    #expect(!DefaultBranchWarning.needed(.commitPush, onDefaultBranch: false))
    #expect(!DefaultBranchWarning.needed(.push, onDefaultBranch: false))
  }

  @Test func wordsFollowTheAction() {
    let push = DefaultBranchWarning(.commitPush, branch: "main", includesCommit: true, terms: Terms())
    #expect(push.title == "Commit & push to default branch?")
    #expect(push.proceed == "Commit & Push to main")
    let create = DefaultBranchWarning(.createPR, branch: "main", includesCommit: false, terms: Terms())
    #expect(create.title == "Push & create PR from default branch?")
    #expect(create.proceed == "Push & Create PR")
  }

  @Test func featureBranchNeedsACommitToNameIt() {
    #expect(DefaultBranchWarning.noFeatureBranchReason(.commitPush, hasChanges: true, branch: "main") == nil)
    #expect(DefaultBranchWarning.noFeatureBranchReason(.push, hasChanges: true, branch: "main")?.contains("doesn’t commit") == true)
    #expect(DefaultBranchWarning.noFeatureBranchReason(.commitPush, hasChanges: false, branch: "main")?.contains("no changes") == true)
  }

  @Test func readsTemporaryWorktreeNames() {
    #expect(ThreadBranch.isTemporary("t3/1a2b3c4d"))
    #expect(ThreadBranch.isTemporary("t3-1a2b3c4d"))
    #expect(ThreadBranch.isTemporary("t3code/0f8fad5b-d9cb-469f-a165-70867728950e"))
    #expect(!ThreadBranch.isTemporary("t3/fix-login"))
    #expect(!ThreadBranch.isTemporary("feature/1a2b3c4d"))
  }
}

@Suite struct StatusTests {
  private func event(_ text: String) throws -> JSON { try JSON.parse(text) }

  /// Recorded from a test server.
  @Test func foldsTheTwoHalves() throws {
    var stream = Repo.Stream()
    let first = stream.apply(try event(
      #"{"_tag":"snapshot","local":{"hasPrimaryRemote":true,"hasWorkingTreeChanges":true,"isDefaultRef":true,"isRepo":true,"refName":"main","workingTree":{"deletions":1,"insertions":3,"files":[{"path":"README.md","insertions":3,"deletions":1}]}},"remote":null}"#))
    #expect(first?.branch == "main")
    #expect(first?.added == 3)
    #expect(first?.files.map(\.path) == ["README.md"])
    #expect(first?.ahead == 0)
    let second = stream.apply(try event(
      #"{"_tag":"remoteUpdated","remote":{"aheadCount":2,"aheadOfDefaultCount":0,"behindCount":1,"hasUpstream":true,"pr":{"number":4,"title":"A","url":"https://example.com/4","state":"open","baseRef":"main","headRef":"x"}}}"#))
    #expect(second?.ahead == 2)
    #expect(second?.behind == 1)
    #expect(second?.pr?.number == 4)
    #expect(second?.branch == "main")
  }

  @Test func foldsHookProgress() throws {
    var progress = Progress("Committing…")
    for line in [
      #"{"kind":"action_started","phases":["commit"]}"#, #"{"kind":"phase_started","label":"Committing...","phase":"commit"}"#,
      #"{"kind":"hook_started","hookName":"pre-commit"}"#, #"{"kind":"hook_output","hookName":"pre-commit","stream":"stderr","text":"2 problems"}"#,
    ] { progress.apply(try event(line)) }
    #expect(progress.label == "Running pre-commit…")
    #expect(progress.line == "2 problems")
    progress.apply(try event(#"{"kind":"hook_finished","hookName":"pre-commit","exitCode":1}"#))
    progress.apply(try event(#"{"kind":"action_failed","phase":"commit","message":"Git command failed."}"#))
    #expect(progress.log == ["Committing…", "2 problems", "pre-commit failed with exit code 1."])
    #expect(progress.failure == "Git command failed.")
  }

  @Test func formatsElapsedTime() {
    #expect(Progress.elapsed(9) == "9s")
    #expect(Progress.elapsed(125) == "2m 5s")
  }

  @Test func readsGitsReasonForARefusal() throws {
    let cause = try event(#"[{"_tag":"Fail","error":{"_tag":"GitCommandError","detail":"git pull failed","reason":"ref_not_found"}}]"#)
    #expect(Failures.describe(ConnectionError.rejected(cause)) == "git pull failed (ref_not_found)")
  }

  @Test func theShortTextSaysWhatGitSaid() {
    let refused = Activity.Failure(
      title: "Action failed", message: "Git command failed in GitVcsDriver.commit (/repo): Cannot commit with unresolved merge conflicts.")
    #expect(refused.summary == "Cannot commit with unresolved merge conflicts.")
    let hook = Activity.Failure(
      title: "Action failed", message: "Git command failed in GitVcsDriver.commit.commit (/repo): Git command exited with a non-zero status.",
      log: ["Committing…", "pre-commit failed with exit code 1."])
    #expect(hook.summary == "pre-commit failed with exit code 1.")
    #expect(Activity.Failure(title: "Pull failed", message: "git pull failed").summary == "git pull failed")
  }

  @Test func readsTheResultsToast() throws {
    let result = try event(
      #"{"branch":{"status":"created","name":"feature/x"},"toast":{"title":"Pushed abc","description":"to origin","cta":{"kind":"run_action","label":"Create PR","action":{"kind":"create_pr"}}}}"#)
    let done = Activity.Done(result: result, terms: Terms())
    #expect(done == Activity.Done(title: "Pushed abc", detail: "to origin", next: .run("Create PR", .createPR)))
    #expect(ThreadBranch.created(result) == "feature/x")
  }
}
