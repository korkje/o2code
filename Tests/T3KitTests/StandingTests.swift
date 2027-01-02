import Foundation
import Testing

@testable import T3Kit

@Suite struct StandingTests {
  private func detail(_ items: [JSON], status: String = "running") throws -> ThreadDetail {
    var detail = ThreadDetail()
    let rows = items.enumerated().map { index, item -> JSON in
      let base: [String: JSON] = [
        "id": .string("i\(index)"), "runId": "r1", "threadId": "t1", "ordinal": .number(Double(index)), "status": "completed",
        "startedAt": "2027-01-01T10:00:00.000Z",
      ]
      return ["item": .object(base.merging(item.object ?? [:]) { $1 }), "visibility": "local"]
    }
    let projection: JSON = ["runs": [["id": "r1", "ordinal": 1, "status": .string(status)]], "visibleTurnItems": .array(rows)]
    detail.apply(["kind": "snapshot", "snapshotSequence": 1, "projection": projection])
    return detail
  }

  @Test func goalSaysWhatItUsedAndWhatCanBeDone() throws {
    let goal = try #require(Goal(["objective": "Green tests", "status": "paused", "checks": 1]))
    #expect(goal.title(isWorking: false) == "Goal paused" && goal.usage == "1 check")
    #expect(goal.canResume(driver: "codex", isBusy: false) && !goal.canResume(driver: "codex", isBusy: true))
    #expect(!goal.canResume(driver: "claudeAgent", isBusy: false) && goal.canClear(driver: "claudeAgent"))
    #expect(!goal.canClear(driver: "antigravity"))
    #expect(Goal(["status": "active"]) == nil)
  }

  @Test func namesWhatWasLeftRunning() throws {
    let server = try #require(LeftRunning(["taskId": "1", "kind": "command", "description": "npm run dev"]))
    let helper = try #require(LeftRunning(["taskId": "2", "kind": "subagent"]))
    #expect(LeftRunning.title([server]) == "Running · npm run dev")
    #expect(helper.label == "Subagent" && helper.holdsThread && !server.holdsThread)
    #expect(LeftRunning.title([server, helper]).hasPrefix("Waiting"))
  }

  @Test func knowsSinceWhenSomethingRuns() throws {
    let thread = try detail([["type": "command_execution", "input": "npm run dev", "nativeItemRef": ["nativeId": "tool-1"], "startedAt": "2027-01-01T10:00:30.000Z"]])
    let named = try #require(LeftRunning(["taskId": "tool-1", "kind": "command"])), other = try #require(LeftRunning(["taskId": "shell-7", "nativeItemId": "tool-1", "kind": "command"]))
    #expect(thread.started(named) != nil && thread.started(named) == thread.started(other))
    #expect(try thread.started(#require(LeftRunning(["taskId": "tool-2", "kind": "command"]))) == nil)
  }

  @Test func stopThatHangsIsKnown() throws {
    let asked: JSON = ["type": "run_interrupt_request", "message": "", "status": "running"]
    #expect(try detail([asked]).stopping?.isUnanswered == false)
    let hangs: JSON = ["type": "run_interrupt_request", "message": "", "status": "running", "unresponsiveAt": "2027-01-01T10:01:00.000Z"]
    #expect(try detail([hangs]).stopping?.isUnanswered == true)
    #expect(try detail([hangs, ["type": "run_interrupt_result", "message": "Stopped"]]).stopping == nil)
    #expect(try detail([asked], status: "completed").stopping == nil)
  }

  @Test func tasksOfAnEndedTurnDoNotRun() throws {
    let list: JSON = ["type": "todo_list", "steps": [["text": "a", "status": "completed"], ["text": "b", "status": "running"]]]
    #expect(try detail([list]).tasks.map(\.state) == [.completed, .running])
    #expect(try detail([list], status: "completed").tasks.map(\.state) == [.completed, .pending])
  }

  @Test func noticeNamesTheServerToSignInTo() throws {
    let found = try detail([["type": "system_notice", "message": "x", "providerThreadId": "p1", "mcpSignIn": ["server": "figma"]]]).entries.first?.signIn
    #expect(found?.server == "figma" && found?.threadId == "p1")
  }

  private func remembered(_ tokens: Double, status: String = "completed", more: [JSON] = [], forgets: Bool = false) -> ThreadDetail {
    var detail = ThreadDetail()
    let turn: JSON = ["id": "p1", "tokenUsage": ["usedTokens": .number(tokens), "updatedAt": "2027-01-01T10:00:00.000Z", "promptCacheTtlMs": 300_000]]
    let projection: JSON = [
      "runs": [["id": "r1", "ordinal": 1, "status": .string(status), "startedAt": "2027-01-01T09:00:00.000Z", "providerInstanceId": "a"]],
      "visibleTurnItems": .array(more), "providerTurns": [turn],
      "providerSessions": [["providerInstanceId": "a", "capabilities": ["turns": ["supportsNativeResume": .bool(!forgets)]]]],
    ]
    detail.apply(["kind": "snapshot", "snapshotSequence": 1, "projection": projection])
    return detail
  }

  @Test func largeMemoryGetsDearOnceItIsOld() throws {
    let at = try Date("2027-01-01T10:00:00Z", strategy: .iso8601)
    #expect(remembered(240_000).staleMemory(at: at.addingTimeInterval(400))?.tokens == 240_000)
    #expect(remembered(240_000).staleMemory(at: at.addingTimeInterval(200)) == nil)
    #expect(remembered(90_000).staleMemory(at: at.addingTimeInterval(400)) == nil)
    #expect(remembered(240_000, status: "running").staleMemory(at: at.addingTimeInterval(400)) == nil)
    let summed: JSON = ["visibility": "local", "item": ["id": "c", "type": "compaction", "status": "completed", "ordinal": 2, "completedAt": "2027-01-01T10:01:00.000Z"]]
    #expect(remembered(240_000, more: [summed]).staleMemory(at: at.addingTimeInterval(400)) == nil)
  }

  @Test func goesOnOnlyWithWhatWasCutShort() {
    #expect(remembered(1, status: "interrupted").resumable?.id == "r1")
    #expect(remembered(1, status: "completed").resumable == nil && remembered(1, status: "failed").resumable == nil)
    #expect(remembered(1, status: "interrupted", forgets: true).resumable == nil)
  }
}
