import Foundation
import Testing

@testable import T3Kit

/// What a person's choices for this Mac do to the thread list and to a thread.
struct ChoiceEffectTests {
  private func thread(_ id: String, _ more: [String: JSON] = [:]) throws -> ThreadSummary {
    try #require(ThreadSummary(.object(["id": .string(id), "projectId": "p", "latestRunId": "r", "status": "idle"].merging(more) { $1 })))
  }

  @Test func busyThreadsCanStayAmongTheOthers() throws {
    let threads = [try thread("idle"), try thread("busy", ["status": "running", "activityRunStatus": "running"])]
    #expect(ThreadShelves(threads, now: .now).working.map(\.id) == ["busy"])
    let together = ThreadShelves(threads, now: .now, separatesWorking: false)
    #expect(together.working.isEmpty && Set(together.active.map(\.id)) == ["idle", "busy"])
    // They can be dragged there too.
    let busy = try #require(together.active.first { $0.id == "busy" })
    let from = try #require(together.active.firstIndex(of: busy))
    let move = ThreadMove(busy, to: .active, at: from == 0 ? 2 : 0, shown: together, all: together) { _ in true }
    #expect(move?.applied(to: together).active.firstIndex(of: busy) == 1 - from)
  }

  @Test func readsLinkedPullRequests() throws {
    func link(_ number: Int, _ more: [String: JSON] = [:]) -> JSON {
      .object(["repository": "o/r", "number": .number(Double(number)), "url": .string("https://github.com/o/r/pull/\(number)")].merging(more) { $1 })
    }
    let row = try thread("t", [
      "pullRequests": [link(1, ["source": "manual", "snapshot": ["state": "merged", "title": "One"]]), link(2, ["source": "stack-dismissed"])],
      "linkedPullRequest": link(3), "branchPullRequest": link(2),
    ])
    // The one a person removed doesn't come back through the branch.
    #expect(row.pullRequests.map(\.number) == [1, 3])
    #expect(row.pullRequests[0].state == .merged && row.pullRequests[0].title == "One" && row.pullRequests[1].state == nil)
  }

  @Test func hidesToolCalls() throws {
    func entry(_ id: String, _ item: JSON) throws -> Entry { try #require(Entry(.object((item.object ?? [:]).merging(["id": .string(id)]) { $1 }))) }
    let fine = try entry("fine", ["type": "command_execution", "status": "completed", "input": "ls", "exitCode": 0])
    let broken = try entry("broken", ["type": "command_execution", "status": "completed", "input": "ls", "exitCode": 1])
    let thought = try entry("thought", ["type": "reasoning", "status": "completed", "text": "Hm"])
    let answer = try entry("answer", ["type": "assistant_message", "status": "completed", "text": "Done"])
    let blocks: [Block] = [.work(Stretch(id: "work:1", entries: [fine, broken, thought], fold: "Worked for 3s")), .answer(answer)]
    func left(_ toolCalls: Transcript.ToolCalls, isRunning: Bool = false) -> [String] {
      Transcript.blocks(blocks, showing: toolCalls, isRunning: isRunning).flatMap { block in
        if case .work(let stretch) = block { stretch.entries.map(\.id) } else { [block.id] }
      }
    }
    #expect(left(.all) == ["fine", "broken", "thought", "answer"])
    #expect(left(.failures) == ["broken", "thought", "answer"])
    #expect(left(.none) == ["thought", "answer"])
    #expect(left(.answersOnly) == ["answer"])
    #expect(left(.answersOnly, isRunning: true) == [])
  }

  @Test func commandReturnMovesAsideWhenItSends() {
    func rule(_ command: String) -> JSON { ["command": .string(command), "shortcut": ["key": "enter", "modKey": true]] }
    let rules = KeyRules([rule("composer.sendBackground"), rule("something.else")]).withCommandReturnFree
    #expect(rules.command(for: [.init("enter", command: true, shift: true)]) { _ in true } == "composer.sendBackground")
    #expect(rules.command(for: [.init("enter", command: true)]) { _ in true } == "something.else")
  }
}
