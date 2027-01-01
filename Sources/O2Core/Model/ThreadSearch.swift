import Foundation
import Observation
import T3Kit

/// Looks for words in the messages of all threads, on every connected server.
@Observable package final class ThreadSearch {
  package struct Hit: Sendable {
    package let thread: Ref
    package let snippet: String
    let quality: Double
  }

  package private(set) var hits: [Hit] = []
  package private(set) var isSearching = false
  package private(set) var failed = false

  /// Waits until the typing rests. Cancel it when the words change.
  package func run(_ query: String, on servers: [Server]) async {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    failed = false
    guard term.count >= 2 else { (hits, isSearching) = ([], false); return }
    isSearching = true
    try? await Task.sleep(for: .milliseconds(200))
    guard !Task.isCancelled else { return }
    let asked = servers.compactMap { server in server.connection.map { (server.id, $0) } }
    let answers = await withTaskGroup(of: [Hit]?.self) { group in
      for (id, connection) in asked {
        group.addTask {
          guard let reply = try? await connection.call("orchestration.searchThreads", ["query": .string(String(term.prefix(200))), "limit": 50]) else { return nil }
          return Self.read(reply, server: id)
        }
      }
      var answers: [[Hit]?] = []
      for await answer in group { answers.append(answer) }
      return answers
    }
    guard !Task.isCancelled else { return }
    hits = answers.compactMap(\.self).joined().sorted { $0.quality > $1.quality }
    failed = !answers.isEmpty && answers.allSatisfy { $0 == nil }
    isSearching = false
  }

  nonisolated static func read(_ reply: JSON, server: String) -> [Hit] {
    (reply["matches"]?.array ?? []).compactMap { match in
      guard let id = match["threadId"]?.string else { return nil }
      let snippet = (match["snippet"]?.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
      return Hit(thread: Ref(server: server, id: id), snippet: snippet, quality: match["quality"]?.number ?? 0)
    }
  }

  // MARK: What was searched for before

  package private(set) var recent: [String] = AppModel.isStudio ? [] : UserDefaults.standard.stringArray(forKey: "recentThreadSearches") ?? [] {
    didSet { if !AppModel.isStudio { UserDefaults.standard.set(recent, forKey: "recentThreadSearches") } }
  }

  package func remember(_ query: String) {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }
    recent = Array(([query] + recent.filter { $0.localizedCaseInsensitiveCompare(query) != .orderedSame }).prefix(8))
  }

  package func forget() { recent = [] }
}

/// A thread that a search found.
package struct ThreadResult: Identifiable {
  package let thread: ThreadSummary
  /// The words around the match, when it is in a message.
  package let snippet: String?
  package var id: Ref { thread.ref }

  /// Titles that begin with the words, then other titles, branches and projects, then messages.
  static func list(_ query: String, in threads: [ThreadSummary], hits: [ThreadSearch.Hit], project: (ThreadSummary) -> String?) -> [ThreadResult] {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    func rank(_ thread: ThreadSummary) -> Int? {
      if let range = thread.title.localizedStandardRange(of: query) { return range.lowerBound == thread.title.startIndex ? 0 : 1 }
      if thread.branch?.localizedStandardContains(query) == true { return 2 }
      return project(thread)?.localizedStandardContains(query) == true ? 3 : nil
    }
    let named = threads.enumerated().compactMap { place, thread in rank(thread).map { (rank: $0, place: place, thread: thread) } }
      .sorted { ($0.rank, $0.place) < ($1.rank, $1.place) }.map(\.thread)
    var seen = Set(named.map(\.ref))
    let known = Dictionary(threads.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
    return named.map { ThreadResult(thread: $0, snippet: nil) }
      + hits.compactMap { hit in known[hit.thread].flatMap { seen.insert(hit.thread).inserted ? ThreadResult(thread: $0, snippet: hit.snippet) : nil } }
  }
}
