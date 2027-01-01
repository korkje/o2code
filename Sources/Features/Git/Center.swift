import AppKit
import O2Core
import Observation
import SwiftUI
import T3Kit

/// One folder's repository on one server.
struct Checkout: Hashable {
  var server: Server.ID
  var folder: String
}

/// A checkout, with the thread and project that act on it.
struct Place: Hashable {
  var checkout: Checkout
  var threadId: String?
  var projectId: String
  /// The folder the thread works in, not one of the project's other repositories.
  var isThreadFolder = true
  var folder: String { checkout.folder }

  init(checkout: Checkout, threadId: String?, projectId: String, isThreadFolder: Bool = true) {
    (self.checkout, self.threadId, self.projectId, self.isThreadFolder) = (checkout, threadId, projectId, isThreadFolder)
  }
}

extension AppModel {
  /// Where the open thread works.
  var gitPlace: Place? {
    guard let thread = selectedThread, let folder else { return nil }
    return Place(checkout: Checkout(server: thread.serverId, folder: folder), threadId: thread.id, projectId: thread.projectId)
  }
}

/// One folder's status, live while something follows it.
@Observable final class RepoWatch {
  private(set) var repo: Repo?
  private(set) var problem: String?
  private(set) var checkout: Checkout?

  /// Nil until the first answer for this folder is in.
  func repo(at place: Place) -> Repo? { checkout == place.checkout ? repo : nil }

  /// `remote` is off for a folded repository, which shows no upstream and need not have Git ask for it.
  func follow(_ connection: Connection, _ checkout: Checkout, files: Bool = false, remote: Bool = true) async {
    if self.checkout != checkout { (self.checkout, repo) = (checkout, nil) }
    problem = nil
    var stream = Repo.Stream()
    do {
      var payload: [String: JSON] = ["cwd": .string(checkout.folder), "omitWorkingTreeFiles": .bool(!files)]
      if !remote { payload["includeRemote"] = false }
      try await connection.stream("subscribeVcsStatus", .object(payload)) { events in
        for event in events { if let next = stream.apply(event), !Task.isCancelled { repo = next } }
      }
    } catch {
      if !Task.isCancelled { problem = Failures.describe(error) }
    }
  }
}

/// Says when a new connection needs a new subscription.
struct Followed: Hashable {
  var checkout: Checkout?
  var connection: ObjectIdentifier?
  var more = 0

  init(_ checkout: Checkout?, _ connection: Connection?, more: Int = 0) {
    (self.checkout, self.connection, self.more) = (checkout, connection.map(ObjectIdentifier.init), more)
  }
}

enum Sheet: Identifiable {
  case commit(Place)
  case publish(Place)
  case branches(Place)
  case script(ScriptDraft)
  case output(Checkout)

  var id: String {
    switch self {
    case .commit(let place): "commit \(place.folder)"
    case .publish(let place): "publish \(place.folder)"
    case .branches(let place): "branches \(place.folder)"
    case .script(let draft): "script \(draft.scriptId ?? "new")"
    case .output(let checkout): "output \(checkout.folder)"
    }
  }
}

/// The question before an action reaches the default branch.
struct Warning {
  var copy: DefaultBranchWarning
  var noFeatureReason: String?
  var proceed: () -> Void
  var onFeatureBranch: () -> Void
}

/// What the Git rows, sheets and commands share.
@Observable final class GitCenter {
  static let shared = GitCenter()
  /// The open thread's folder.
  let watch = RepoWatch()
  var sheet: Sheet?
  var warning: Warning?
  /// Set once the row's picker should open.
  var showsBranches = false
  /// Publish hosts a test run makes up, so it never asks about real accounts.
  var madeUpDiscovery: JSON?
  /// What a commit sheet had, kept until the commit goes through.
  var commitDrafts: [Checkout: (message: String, excluded: Set<String>)] = [:]
  /// Git rows on screen, so progress can be shown elsewhere when there are none.
  var rowsShown = 0
  /// Rows the branch picker can hang from.
  var branchRowsShown = 0
  /// The repositories a person added to a thread, ahead of what is remembered.
  var pins: [Ref: [String]] = [:]

  @ObservationIgnored private var activities: [Checkout: Activity] = [:]

  func activity(_ checkout: Checkout) -> Activity {
    if let found = activities[checkout] { return found }
    let activity = Activity()
    activities[checkout] = activity
    return activity
  }

  // MARK: Actions

  func perform(_ step: NextStep.Kind, at place: Place, repo: Repo, model: AppModel) {
    switch step {
    case .run(let action): warning = run(action, at: place, repo: repo, model: model)
    case .pull: pull(at: place, repo: repo, model: model)
    case .publish: sheet = .publish(place)
    case .viewPR: if let url = repo.pr.flatMap({ URL(string: $0.url) }) { model.open(link: url) }
    case .blocked: break
    }
  }

  /// Runs it, or returns the question that has to be answered first.
  func run(
    _ action: StackedAction, at place: Place, repo: Repo, model: AppModel, message: String = "", files: [String]? = nil,
    featureBranch: Bool = false, confirmed: Bool = false
  ) -> Warning? {
    let includesCommit = action.commits && (action == .commit || repo.hasChanges || featureBranch)
    if !confirmed, !featureBranch, DefaultBranchWarning.needed(action, onDefaultBranch: repo.isDefaultRef), let branch = repo.branch {
      let again = { [weak self] (onFeature: Bool) in
        _ = self?.run(action, at: place, repo: repo, model: model, message: message, files: files, featureBranch: onFeature, confirmed: true)
      }
      return Warning(
        copy: DefaultBranchWarning(action, branch: branch, includesCommit: includesCommit, terms: repo.terms),
        noFeatureReason: DefaultBranchWarning.noFeatureBranchReason(action, hasChanges: repo.hasChanges, branch: branch),
        proceed: { again(false) }, onFeatureBranch: { again(true) })
    }

    let activity = activity(place.checkout)
    guard !activity.isBusy else { return nil }
    let server = model.server(place.checkout.server)
    guard let connection = server?.connection else {
      activity.fail("Action failed", "Not connected. Nothing was sent.")
      return nil
    }
    var request: [String: JSON] = [
      "actionId": .string(UUID().uuidString.lowercased()), "cwd": .string(place.folder), "action": .string(action.rawValue),
      "projectId": .string(place.projectId),
    ]
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { request["commitMessage"] = .string(trimmed) }
    if featureBranch { request["featureBranch"] = true }
    // The server refuses when someone else moved the checkout in the meantime.
    if let branch = repo.branch { request["expectedBranch"] = .string(branch) }
    if let files { request["filePaths"] = .array(files.map(JSON.string)) }
    if let threadId = place.threadId { request["threadId"] = .string(threadId) }

    // T3 offers to cancel a push, which keeps the commit already made.
    activity.start(action.commits ? "Committing…" : action == .push ? "Pushing…" : "Creating \(repo.terms.short)…", canCancel: action == .push || action == .commitPush)
    activity.task = Task {
      do {
        try await connection.stream("git.runStackedAction", .object(request)) { events in
          for event in events { activity.progress?.apply(event) }
        }
        let result = activity.progress?.result
        if result == nil { return activity.fail("Action failed", activity.progress?.failure ?? "The server ended the action without a result.") }
        if action.commits { commitDrafts[place.checkout] = nil }
        activity.finish(Activity.Done(result: result, terms: repo.terms))
        if let branch = result.flatMap(ThreadBranch.created) { await setThreadBranch(branch, at: place, model: model) }
      } catch {
        if Task.isCancelled || error is CancellationError { return }
        activity.fail("Action failed", activity.progress?.failure ?? Failures.describe(error))
      }
    }
    return nil
  }

  func pull(at place: Place, repo: Repo, model: AppModel) {
    let activity = activity(place.checkout)
    guard !activity.isBusy, let connection = model.server(place.checkout.server)?.connection else { return }
    activity.start("Pulling…")
    activity.task = Task {
      do {
        let result = try await connection.call("vcs.pull", ["cwd": .string(place.folder)])
        let branch = result["refName"]?.string ?? "The branch"
        if result["status"]?.string == "pulled" {
          activity.finish(.init(title: "Pulled", detail: "Updated \(branch) from \(result["upstreamRef"]?.string ?? "upstream")"))
        } else {
          activity.finish(.init(title: "Already up to date", detail: "\(branch) is already synchronized."))
        }
      } catch {
        var message = Failures.describe(error)
        if repo.hasChanges { message += "\nYou have uncommitted changes. Commit or set them aside, then pull again." }
        activity.fail("Pull failed", message)
      }
    }
  }

  func initialize(at place: Place, model: AppModel) {
    let activity = activity(place.checkout)
    guard !activity.isBusy, let connection = model.server(place.checkout.server)?.connection else { return }
    activity.start("Initializing Git…")
    activity.task = Task {
      do {
        _ = try await connection.call("vcs.init", ["cwd": .string(place.folder)])
        activity.finish(.init(title: "Initialized Git"))
        refresh(at: place, model: model)
      } catch {
        activity.fail("Couldn’t initialize Git", Failures.describe(error))
      }
    }
  }

  /// Asks the server to look again, which also picks up what was fetched.
  func refresh(at place: Place, model: AppModel) {
    guard let connection = model.server(place.checkout.server)?.connection else { return }
    Task { _ = try? await connection.call("vcs.refreshStatus", ["cwd": .string(place.folder)]) }
  }

  // MARK: The thread's record

  /// Records on the thread which branch and worktree it is in.
  func setThread(
    _ threadId: String, server: Server.ID, branch: String?, worktree: String??, expected: String??, model: AppModel
  ) async throws {
    guard let connection = model.server(server)?.connection else { throw ConnectionError.closed("not connected") }
    var command: [String: JSON] = [
      "type": "thread.metadata.update", "commandId": .string(UUID().uuidString.lowercased()), "threadId": .string(threadId),
      "branch": JSON(branch),
    ]
    if let worktree { command["worktreePath"] = JSON(worktree) }
    if let expected { command["expectedBranch"] = JSON(expected) }
    _ = try await connection.call("orchestration.dispatchCommand", .object(command), limit: .seconds(60))
  }

  private func setThreadBranch(_ branch: String, at place: Place, model: AppModel) async {
    guard place.isThreadFolder, let threadId = place.threadId else { return }
    do {
      try await setThread(threadId, server: place.checkout.server, branch: branch, worktree: nil, expected: nil, model: model)
    } catch {
      model.problem = Failures.describe(error)
    }
  }
}
