import Foundation

extension ThreadSummary {
  /// Working, or waiting for someone so it can go on.
  public var isAtWork: Bool { [.working, .approval, .question, .waiting].contains(status) }
}

extension ThreadDetail {
  /// The turn a fork brings back: the last finished one, unless a newer one is running
  /// (resolveLatestMergeBackRun).
  public var runToMergeBack: Run? {
    guard let last = runs.values.filter({ ["waiting", "completed"].contains($0.status) }).max(by: { $0.ordinal < $1.ordinal }) else { return nil }
    return runs.values.contains { $0.ordinal > last.ordinal && ["preparing", "starting", "running"].contains($0.status) } ? nil : last
  }
}

/// The agent processes behind a thread.
public enum AgentSession {
  /// The ids to let go of, or none when no process is there (canDetachThreadProviderSession).
  public static func toLetGo(of projection: JSON) -> [String] {
    let sessions = projection["providerSessions"]?.array ?? []
    let threads = projection["providerThreads"]?.array ?? []
    func isLive(_ session: JSON) -> Bool { !["stopped", "error"].contains(session["status"]?.string ?? "stopped") }
    let current = projection["thread"]?["activeProviderThreadId"]?.string
    let thread = threads.first { current != nil && $0["id"]?.string == current }
      ?? threads.first { $0["appThreadId"]?.string == projection["thread"]?["id"]?.string && $0["providerSessionId"]?.string != nil }
    let session = if let id = thread?["providerSessionId"]?.string { sessions.first { $0["id"]?.string == id } } else { sessions.last(where: isLive) }
    guard let session, isLive(session) else { return [] }
    return sessions.compactMap { $0["id"]?.string }
  }
}
