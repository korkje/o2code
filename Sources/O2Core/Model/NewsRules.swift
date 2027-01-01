import Foundation
import T3Kit

/// What can open beside a thread on its own.
package enum NewsOffer: Equatable { case subagents, pullRequest(LinkedPullRequest), changes }

/// Decides when something new is worth a look: subagents first, then a pull request, and otherwise
/// what a turn changed when that is more than a little.
package struct NewsRules {
  package struct News: Equatable {
    /// The subagents at work.
    package var agents: Set<String> = []
    package var pullRequests: [LinkedPullRequest] = []
    /// The turn that runs.
    package var run: String?
    /// The last turn that ended well, and what it changed once that is known.
    package var completed: String?
    package var changes: [Entry.File]?

    package init(agents: Set<String> = [], pullRequests: [LinkedPullRequest] = [], run: String? = nil, completed: String? = nil, changes: [Entry.File]? = nil) {
      (self.agents, self.pullRequests, self.run, self.completed, self.changes) = (agents, pullRequests, run, completed, changes)
    }
  }

  private var seenAgents: Set<String>?
  private var seenRequests: Set<String> = []
  private var run: String?
  /// A turn that ended here, until its changes are known.
  private var ended: String?

  package init() {}

  /// What was there when the thread opened is not news.
  package mutating func offer(_ news: News) -> NewsOffer? {
    defer {
      seenAgents = (seenAgents ?? []).union(news.agents)
      run = news.run
    }
    guard let seenAgents else {
      seenRequests = Set(news.pullRequests.map(\.url))
      return nil
    }
    if let run, news.run == nil { ended = run } else if news.run != nil { ended = nil }
    if !news.agents.subtracting(seenAgents).isEmpty { return .subagents }
    // While subagents work, they stay in view.
    guard news.agents.isEmpty else { return nil }
    if let request = news.pullRequests.first(where: { !seenRequests.contains($0.url) }) {
      seenRequests.formUnion(news.pullRequests.map(\.url))
      return .pullRequest(request)
    }
    guard news.pullRequests.isEmpty, let ended, news.completed == ended, let changes = news.changes else { return nil }
    self.ended = nil
    return changes.count >= 3 || changes.reduce(0, { $0 + $1.added + $1.removed }) >= 50 ? .changes : nil
  }
}
