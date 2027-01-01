import T3Kit
import Testing

@testable import O2Core
@testable import T3Kit

@MainActor struct NewsTests {
  private let files = [Entry.File(path: "a", added: 1, removed: 0), .init(path: "b", added: 1, removed: 0), .init(path: "c", added: 1, removed: 0)]

  private func request(_ number: Int) throws -> LinkedPullRequest {
    try #require(LinkedPullRequest(["repository": "o/r", "number": .number(Double(number)), "url": .string("https://example.com/o/r/pull/\(number)")]))
  }

  @Test func whatWasThereIsNotNews() throws {
    var rules = NewsRules()
    #expect(rules.offer(.init(agents: ["a"], pullRequests: [try request(1)], completed: "r", changes: files)) == nil)
    #expect(rules.offer(.init(pullRequests: [try request(1)], completed: "r", changes: files)) == nil)
  }

  @Test func subagentsComeBeforePullRequests() throws {
    var rules = NewsRules()
    _ = rules.offer(.init(run: "r"))
    #expect(rules.offer(.init(agents: ["a"], pullRequests: [try request(1)], run: "r")) == .subagents)
    #expect(rules.offer(.init(agents: ["a"], pullRequests: [try request(1)], run: "r")) == nil)
    #expect(rules.offer(.init(pullRequests: [try request(1)], run: "r")) == .pullRequest(try request(1)))
    #expect(rules.offer(.init(pullRequests: [try request(1)], completed: "r", changes: files)) == nil)
  }

  @Test func largerChangesOpenOnceTheyAreKnown() {
    var rules = NewsRules()
    _ = rules.offer(.init(run: "r"))
    #expect(rules.offer(.init(completed: "r")) == nil)
    #expect(rules.offer(.init(completed: "r", changes: files)) == .changes)
    #expect(rules.offer(.init(completed: "r", changes: files)) == nil)
  }

  @Test func smallChangesAndFailedTurnsStayQuiet() {
    var rules = NewsRules()
    _ = rules.offer(.init(run: "r"))
    #expect(rules.offer(.init(completed: "r", changes: [files[0]])) == nil)
    #expect(rules.offer(.init(run: "s")) == nil)
    #expect(rules.offer(.init()) == nil)
  }

  @Test func sameBranchOrOwnWorktreeIsNoMismatch() {
    #expect(Checkouts.mismatch(thread: "a", worktree: nil, current: "b") == "b")
    #expect(Checkouts.mismatch(thread: "a", worktree: nil, current: "a") == nil)
    #expect(Checkouts.mismatch(thread: "a", worktree: "/w", current: "b") == nil)
    #expect(Checkouts.mismatch(thread: nil, worktree: nil, current: "b") == nil)
  }
}
