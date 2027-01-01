import Foundation
import O2Core
import Observation
import T3Kit

/// The branches of one folder, a page at a time.
@Observable final class BranchList {
  enum Kind: String, CaseIterable {
    case all, local, remote
    var title: String { rawValue.capitalized }
  }

  private(set) var branches: [Branch] = []
  private(set) var total = 0
  private(set) var nextCursor: Int?
  private(set) var isLoading = false
  private(set) var isLoaded = false
  private(set) var problem: String?

  private var pages: [[Branch]] = []
  private var request: (folder: String, query: String, kind: Kind)?
  private var generation = 0

  func load(_ connection: Connection, folder: String, query: String, kind: Kind) async {
    request = (folder, Branch.newName(query), kind)
    generation += 1
    (pages, nextCursor) = ([], nil)
    await page(connection, after: nil)
  }

  func loadMore(_ connection: Connection) async {
    guard let nextCursor, !isLoading else { return }
    await page(connection, after: nextCursor)
  }

  private func page(_ connection: Connection, after cursor: Int?) async {
    guard let request else { return }
    let asked = generation
    isLoading = true
    var payload: [String: JSON] = ["cwd": .string(request.folder), "limit": 100]
    if !request.query.isEmpty { payload["query"] = .string(request.query) }
    if request.kind != .all { payload["refKind"] = .string(request.kind.rawValue) }
    if let cursor { payload["cursor"] = .number(Double(cursor)) }
    do {
      let result = try await connection.call("vcs.listRefs", .object(payload))
      // A newer search has taken over.
      guard asked == generation else { return }
      pages.append((result["refs"]?.array ?? []).compactMap(Branch.init))
      let merged = Branch.merged(pages)
      branches = request.kind == .all ? Branch.withoutShadowed(merged) : merged
      nextCursor = result["nextCursor"]?.int
      total = result["totalCount"]?.int ?? branches.count
      (problem, isLoaded) = (nil, true)
    } catch {
      guard asked == generation else { return }
      if !Task.isCancelled { problem = Failures.describe(error) }
    }
    isLoading = false
  }
}

extension GitCenter {
  /// Picks a branch for the thread, as T3's picker does: a branch in a worktree moves the thread
  /// there, any other one is checked out where the thread is.
  func select(_ listed: Branch, thread: ThreadSummary, project: Project, model: AppModel) {
    let checkout = Checkout(server: thread.serverId, folder: thread.worktree ?? project.path)
    let activity = activity(checkout)
    guard !activity.isBusy, let connection = model.server(thread.serverId)?.connection else { return }
    let isRunning = model.openThread?.id == thread.ref && model.openThread?.detail.activeRun != nil
    activity.start("Switching to \(listed.localName)…")
    activity.task = Task {
      var branch = listed
      if let worktree = listed.worktree {
        // The list can be older than a checkout made elsewhere, so the worktree is asked again.
        let payload: JSON = ["cwd": .string(worktree), "query": .string(listed.name), "refKind": "local", "limit": 1]
        let fresh = try? await connection.call("vcs.listRefs", payload)
        branch = BranchTarget.confirmed(listed, fresh.map { ($0["refs"]?.array ?? []).compactMap(Branch.init) })
      }
      let target = BranchTarget(branch, project: project.path, root: nil, worktree: thread.worktree)
      if BranchTarget.isBlocked(current: thread.worktree, next: target.worktree, isRunning: isRunning) {
        return activity.fail("Couldn’t switch branch", BranchTarget.blockedReason)
      }
      let name = branch.localName
      let moves = target.worktree != thread.worktree
      do {
        if target.reusesWorktree && !target.staysInCheckout {
          try await setThread(thread.id, server: thread.serverId, branch: branch.name, worktree: .some(target.worktree), expected: nil, model: model)
          return activity.clear()
        }
        // The server can refuse the move, so it is asked before Git changes a checkout others share.
        if moves {
          try await setThread(thread.id, server: thread.serverId, branch: name, worktree: .some(target.worktree), expected: nil, model: model)
        }
      } catch {
        return activity.fail("Couldn’t switch branch", Failures.describe(error))
      }
      do {
        let result = try await connection.call("vcs.switchRef", ["cwd": .string(target.folder), "refName": .string(branch.name)])
        let next = branch.isRemote ? result["refName"]?.string ?? name : name
        if !(moves && next == name) {
          try await setThread(thread.id, server: thread.serverId, branch: next, worktree: .some(target.worktree), expected: nil, model: model)
        }
        activity.clear()
        if let place = model.gitPlace { refresh(at: place, model: model) }
      } catch {
        activity.fail("Couldn’t switch branch", Failures.describe(error))
        if moves {
          try? await setThread(
            thread.id, server: thread.serverId, branch: thread.branch, worktree: .some(thread.worktree), expected: .some(name), model: model)
        }
      }
    }
  }

  func restore(_ branch: String, thread: ThreadSummary, place: Place, model: AppModel) {
    let activity = activity(place.checkout)
    guard !activity.isBusy, let connection = model.server(thread.serverId)?.connection else { return }
    activity.start("Switching to \(branch)…")
    activity.task = Task {
      do {
        _ = try await connection.call("vcs.switchRef", ["cwd": .string(place.checkout.folder), "refName": .string(branch)])
        activity.clear()
        refresh(at: place, model: model)
      } catch { activity.fail("Couldn’t switch branch", Failures.describe(error)) }
    }
  }

  func createBranch(_ typed: String, thread: ThreadSummary, project: Project, model: AppModel) {
    let name = Branch.newName(typed)
    let folder = thread.worktree ?? project.path
    let activity = activity(Checkout(server: thread.serverId, folder: folder))
    guard !name.isEmpty, !activity.isBusy, let connection = model.server(thread.serverId)?.connection else { return }
    activity.start("Creating \(name)…")
    activity.task = Task {
      do {
        let result = try await connection.call("vcs.createRef", ["cwd": .string(folder), "refName": .string(name), "switchRef": true])
        try await setThread(
          thread.id, server: thread.serverId, branch: result["refName"]?.string ?? name, worktree: .some(thread.worktree), expected: nil,
          model: model)
        activity.clear()
      } catch {
        activity.fail("Couldn’t create branch", Failures.describe(error))
      }
    }
  }

  /// Git refuses a worktree with changes unless forced; `failed` gets the words for asking again.
  func removeWorktree(_ path: String, project: Project, force: Bool, model: AppModel, done: @escaping (_ failed: String?) -> Void) {
    guard let connection = model.server(project.serverId)?.connection else { return done("Not connected. Nothing was removed.") }
    Task {
      do {
        var payload: [String: JSON] = ["cwd": .string(project.path), "path": .string(path)]
        if force { payload["force"] = true }
        _ = try await connection.call("vcs.removeWorktree", .object(payload))
        done(nil)
      } catch {
        done(Failures.describe(error))
      }
    }
  }
}
