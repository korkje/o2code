import Foundation
import Observation
import T3Kit

/// The branches that projects have checked out, asked for when a thread's card wants to know.
@Observable package final class Checkouts {
  package static let shared = Checkouts()
  private var branches: [Ref: String] = [:]
  @ObservationIgnored private var askedAt: [Ref: Date] = [:]

  private struct Enough: Error {}

  /// What the project has checked out, when the thread works there but was given another branch.
  package func mismatch(_ thread: ThreadSummary) -> String? {
    Self.mismatch(thread: thread.branch, worktree: thread.worktree, current: branches[thread.projectRef])
  }

  nonisolated static func mismatch(thread: String?, worktree: String?, current: String?) -> String? {
    guard worktree == nil, let thread, let current, current != thread else { return nil }
    return current
  }

  package func look(at thread: ThreadSummary, _ model: AppModel) async {
    let ref = thread.projectRef
    guard thread.worktree == nil, thread.branch != nil, let project = model.project(ref), !project.isScratch,
      let connection = model.server(ref.server)?.connection, askedAt[ref].map({ $0.timeIntervalSinceNow < -10 }) ?? true
    else { return }
    askedAt[ref] = .now
    var found: String??
    // It is a stream without end, and its first answer is all that is needed.
    try? await connection.stream(GitStatus.method, GitStatus.request(folder: project.path)) { events in
      for event in events where event["local"] != nil {
        found = .some(GitStatus(event: event)?.branch)
        throw Enough()
      }
    }
    if let found { branches[ref] = found } else { askedAt[ref] = nil }
  }
}
