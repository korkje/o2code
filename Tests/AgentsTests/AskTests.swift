import Foundation
import T3Kit
import Testing

@testable import Agents

@Suite struct AskTests {
  @Test func reportShowsOnlyWhatIsInIt() throws {
    let report = try #require(FeedbackReport([
      "id": "i1", "threadId": "t1",
      "preview": ["kind": "wrong_docs", "subject": "preview_open", "actual": "It failed", "trace": ["turns": 3, "textTurns": 0, "entries": []]],
    ]))
    #expect(report.fields.map(\.name) == ["Kind", "About", "Happened"] && report.fields[0].value == "Wrong docs")
    #expect(report.conversation == nil)
    #expect(report.outline.map(FeedbackReport.summary) == "Outline of 3 recent turns, no message text")
    #expect(FeedbackReport(["id": "i1", "threadId": "t1"]) == nil)
  }

  @Test func outlineTellsWhetherWordsGoAlong() {
    let trace: JSON = [
      "turns": 1, "textTurns": 1, "truncated": true,
      "entries": [["type": "user", "turn": 1, "length": 12, "text": "Why?"], ["type": "tool", "turn": 1, "tool": "open", "outcome": "failed"]],
    ]
    #expect(FeedbackReport.summary(trace) == "Outline of 1 recent turn, message text of the last turn, shortened to fit")
    let lines = FeedbackReport.lines(trace)
    #expect(lines.map(\.head) == ["Turn 1 · You · 12 characters", "Turn 1 · open · failed"] && lines[0].text == "Why?")
  }

  @Test func workspaceLimitIsForTheAdmin() {
    var limit = Banners.Limit(runID: "r", resetAt: .now, code: "subscription_sharing_workplace_individual_usage_limit_exceeded")
    #expect(limit.isWorkspaceLimit && limit.title() == "ChatGPT usage limit reached" && limit.description(now: .now).contains("workspace"))
    limit.code = nil
    #expect(!limit.isWorkspaceLimit && limit.title() == "Usage limit reached")
  }
}
