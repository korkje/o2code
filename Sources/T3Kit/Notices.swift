import Foundation

/// Finds the moments worth telling a person about: a thread that needs them, or one that is done.
/// Follows one server from its first list on, by T3's rules.
public struct NoticeGate: Sendable {
  public enum Kind: Sendable { case needsYou, done }

  private struct Known: Sendable {
    /// What the thread asked for since it last needed nothing.
    var asked: Set<String> = []
    /// The newest finished turn that was told about, or skipped on purpose.
    var done = Date.distantPast
  }
  private var known: [String: Known] = [:]

  public init() {}

  public mutating func observe(_ threads: [ThreadSummary], now: Date) -> [(thread: ThreadSummary, kind: Kind)] {
    let first = known.isEmpty
    var out: [(ThreadSummary, Kind)] = []
    var next: [String: Known] = [:]
    for thread in threads where !thread.isChild || thread.isSideChat {
      let before = known[thread.id]
      var state = before ?? Known()
      let isNew = first || before == nil
      if let key = thread.attention {
        let fresh = state.asked.insert(key).inserted
        if fresh, !isNew, !thread.isArchived { out.append((thread, .needsYou)) }
      } else {
        state.asked = []
      }
      if let done = thread.finishedAt, done > state.done {
        state.done = done
        if !isNew, !thread.isArchived, thread.attention == nil, thread.shelf(at: now) != .snoozed { out.append((thread, .done)) }
      }
      next[thread.id] = state
    }
    known = next
    return out
  }
}

extension ThreadSummary {
  /// Names what the thread needs a person for now, so the same thing is told only once.
  var attention: String? {
    switch status {
    case .approval, .question: "\(status.rawValue) \(askingChildId ?? "") \(askedAt?.timeIntervalSince1970 ?? 0)"
    case .failed, .limited: "\(status.rawValue) \(runCompletedAt?.timeIntervalSince1970 ?? 0)"
    default: nil
    }
  }

  /// When the latest turn ended by itself, with nothing going on since.
  var finishedAt: Date? { canBeUnread && [.ready, .plan].contains(status) ? runCompletedAt : nil }

  public var noticeTitle: String {
    switch status {
    case .approval: "Approval Needed"
    case .question: "Input Needed"
    case .failed: "Thread Failed"
    case .limited: "Usage Limit Reached"
    default: "Thread Completed"
    }
  }
}
