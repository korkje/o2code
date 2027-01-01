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
}
