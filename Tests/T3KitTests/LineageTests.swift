import Testing

@testable import T3Kit

@Suite struct LineageTests {
  private func detail(_ runs: [(Double, String)]) -> ThreadDetail {
    var detail = ThreadDetail()
    _ = detail.apply(["kind": "snapshot", "projection": ["runs": .array(runs.map { ["id": .string("r\($0.0)"), "ordinal": .number($0.0), "status": .string($0.1)] })]])
    return detail
  }

  @Test func mergesBackTheLastFinishedTurn() {
    #expect(detail([(1, "completed"), (2, "completed"), (3, "failed")]).runToMergeBack?.ordinal == 2)
    #expect(detail([(1, "completed"), (2, "running")]).runToMergeBack == nil)
    #expect(detail([(1, "cancelled")]).runToMergeBack == nil)
  }

  @Test func letsGoOfLiveSessionsOnly() {
    func projection(_ status: String) -> JSON {
      [
        "thread": ["id": "t", "activeProviderThreadId": "p"],
        "providerThreads": [["id": "p", "providerSessionId": "s"]],
        "providerSessions": [["id": "s", "status": .string(status)]],
      ]
    }
    #expect(AgentSession.toLetGo(of: projection("ready")) == ["s"])
    #expect(AgentSession.toLetGo(of: projection("stopped")) == [])
    #expect(AgentSession.toLetGo(of: [:]) == [])
  }
}
