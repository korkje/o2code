import Foundation
import T3Kit
import Testing

@testable import Workflows

/// Cases from T3's packages/client-runtime/src/workflows.test.ts.

private func at(_ minute: Int, _ second: Int = 0) -> String {
  "2026-11-01T00:\(String(format: "%02d:%02d", minute, second)).000Z"
}

private func run(_ id: String, _ change: (inout WorkflowRun) -> Void = { _ in }) -> WorkflowRun {
  var run = WorkflowRun(id: id, workflow: "release", version: 1, title: id, startedAt: at(0), updatedAt: at(0))
  change(&run)
  return run
}

private func step(
  _ name: String, _ kind: String, _ from: String, _ to: String?, _ change: (inout WorkflowStep) -> Void = { _ in }
) -> WorkflowStep {
  var step = WorkflowStep(name: name, kind: kind, status: to == nil ? "running" : "completed", startedAt: from, endedAt: to)
  change(&step)
  return step
}

private func question(_ runId: String, _ request: JSON = ["title": "Ship?"]) -> WorkflowQuestion {
  WorkflowQuestion(runId: runId, name: "approve", request: request, askedAt: at(1))
}

private func date(_ text: String) -> Date { JSON.parseDate(text)! }

@Suite struct GroupTests {
  private let registered = [
    WorkflowSummary(name: "release", version: 1, triggers: ["webhook tags"]), WorkflowSummary(name: "check", version: 1),
    WorkflowSummary(name: "report", version: 2, triggers: ["daily at 09:00"]),
  ]

  @Test func putsWhatWaitsOnAPersonFirst() {
    let groups = RunGroups(
      workflows: registered,
      runs: [
        run("done") { ($0.status, $0.endedAt) = (.completed, at(9)) },
        run("busy"),
        run("parent") { ($0.status, $0.detail) = (.waiting, "check") },
        run("child") { ($0.workflow, $0.status, $0.parentRunId, $0.parentStep) = ("check", .paused, "parent", "check") },
        run("asks") { ($0.workflow, $0.status, $0.detail) = ("old", .waiting, "approve") },
        run("orphan") { ($0.workflow, $0.status, $0.endedAt, $0.parentRunId) = ("old", .completed, at(8), "x") },
      ], questions: [question("asks")])
    #expect(groups.needsYou.map(\.id) == ["parent", "asks"])
    #expect(groups.needsYou.first?.children.map(\.id) == ["child"])
    #expect(groups.sections.map(\.name) == ["release", "old", "check", "report"])
    #expect(groups.sections.map(\.neverRan) == [false, false, false, true])
    #expect(groups.sections.map { ($0.active + $0.finished).map(\.id) } == [["busy", "done"], ["orphan"], [], []])
    #expect(groups.everyNode.map(\.id) == ["parent", "child", "asks", "busy", "done", "orphan"])
  }

  private func told(_ change: (inout WorkflowRun) -> Void, _ questions: [WorkflowQuestion] = []) -> String {
    let node = RunGroups(workflows: [], runs: [run("a", change)], questions: questions).everyNode[0]
    return "\(RunState(node).word): \(node.now)"
  }

  @Test func givesARunAWordAndSaysWhatItIsAt() {
    #expect(told { ($0.status, $0.detail) = (.waiting, "agent review") } == "Working: review is working")
    #expect(told { ($0.status, $0.detail) = (.waiting, "sleep night") } == "Sleeping: Sleeping at night")
    #expect(told { ($0.status, $0.detail) = (.waiting, "ci") } == "Waiting: Waiting for ci")
    #expect(told({ ($0.status, $0.detail) = (.waiting, "approve") }, [question("a")]) == "Needs you: Asks: Ship?")
    #expect(told { ($0.status, $0.detail) = (.paused, "build: exit 1\n  at build.ts") } == "Paused: build: exit 1")
    #expect(told { ($0.status, $0.endedAt, $0.result) = (.completed, at(1), ["merged": "ba6ac73"]) } == "Done: merged: ba6ac73")
    #expect(told { ($0.status, $0.endedAt, $0.detail) = (.cancelled, at(1), "superseded") } == "Cancelled: superseded")
  }

  @Test func saysARunNeedsYouWhileARunItInvokedAsks() {
    func told(_ status: RunStatus, _ detail: String?) -> String {
      let groups = RunGroups(
        workflows: [],
        runs: [
          run("parent") { ($0.status, $0.detail) = (status, detail) },
          run("child") { ($0.workflow, $0.status, $0.parentRunId) = ("check", .waiting, "parent") },
        ], questions: [question("child")])
      return "\(RunState(groups.needsYou[0]).word): \(groups.needsYou[0].now)"
    }
    for detail in ["agent review", "sleep night", "queue builders"] {
      #expect(told(.waiting, detail) == "Needs you: child: Asks: Ship?")
    }
    #expect(told(.running, nil) == "Needs you: child: Asks: Ship?")
  }

  @Test func sortsRunsIntoTheThreeLists() {
    let groups = RunGroups(
      workflows: [],
      runs: [
        run("old") { ($0.status, $0.endedAt, $0.updatedAt) = (.completed, at(1), at(1)) },
        run("busy") { $0.updatedAt = at(2) },
        run("stuck") { ($0.status, $0.updatedAt) = (.paused, at(3)) },
        run("new") { ($0.status, $0.endedAt, $0.updatedAt) = (.completed, at(4), at(4)) },
      ], questions: [])
    #expect(groups.list(.needsYou).map(\.id) == ["stuck"])
    #expect(groups.list(.running).map(\.id) == ["busy"])
    #expect(groups.list(.all).map(\.id) == ["stuck", "busy", "new", "old"])
    #expect(groups.defaultTab == .needsYou)
    #expect(RunGroups(workflows: [], runs: [run("busy")], questions: []).defaultTab == .running)
    #expect(RunGroups(workflows: [], runs: [run("old") { ($0.status, $0.endedAt) = (.completed, at(1)) }], questions: []).defaultTab == .all)
    let invoked = RunGroups(
      workflows: [], runs: [run("parent"), run("child") { ($0.workflow, $0.parentRunId) = ("check", "parent") }, run("other")], questions: [])
    #expect(invoked.list(.all).filter { $0.involves("check") }.map(\.id) == ["parent"])
  }

  @Test func hidesRunsAWorkflowSkippedUnlessAsked() {
    let runs = [run("a"), run("b") { ($0.status, $0.endedAt) = (.skipped, at(1)) }, run("c") { ($0.status, $0.parentRunId) = (.skipped, "a") }]
    #expect(RunGroups.listed(runs, showSkipped: false).runs.map(\.id) == ["a", "c"])
    #expect(RunGroups.listed(runs, showSkipped: false).skipped == 1)
    #expect(RunGroups.listed(runs, showSkipped: true).runs.count == 3)
  }

  @Test func keepsAStatusFromANewerServer() {
    let parsed = WorkflowRun(["runId": "a", "status": "hibernating"])!
    #expect(RunState(RunNode(run: parsed)).word == "Hibernating")
  }
}

@Suite struct SnapshotTests {
  @Test func keepsTheListAFreshSnapshotWouldShow() {
    func sent(_ run: WorkflowRun) -> JSON {
      ["runId": .string(run.id), "startedAt": .string(run.startedAt), "status": .string(run.status == .completed ? "completed" : "running")]
    }
    func asked(_ runId: String, _ at: String, _ title: String = "Ship?") -> JSON {
      ["runId": .string(runId), "name": "approve", "askedAt": .string(at), "request": ["title": .string(title)]]
    }
    var snapshot = RunsSnapshot()
    snapshot.apply([
      "workflows": [],
      "runs": [sent(run("c") { $0.startedAt = at(3) }), sent(run("b") { $0.startedAt = at(2) }), sent(run("a"))],
      "questions": [asked("b", at(1)), asked("c", at(1))],
    ])
    snapshot.apply([
      "_tag": "changed",
      "runs": [sent(run("b") { ($0.startedAt, $0.status) = (at(2), .completed) }), sent(run("d") { $0.startedAt = at(4) })],
      "removed": ["a"],
      "questions": [asked("d", at(2)), asked("c", at(1), "Ship now?")],
      "closed": [["runId": "b", "name": "approve"]],
    ])
    #expect(snapshot.runs.map(\.id) == ["d", "c", "b"])
    #expect(snapshot.runs.map(\.status) == [.running, .running, .completed])
    #expect(snapshot.questions.map(\.runId) == ["c", "d"])
    #expect(QuestionView(snapshot.questions[0]).title == "Ship now?")
  }
}

@Suite struct TimelineTests {
  @Test func keepsTheBeatsAndFoldsTheBookkeeping() {
    let parent = run("r") { ($0.startedAt, $0.endedAt) = (at(0), at(10)) }
    let child = run("c") { ($0.parentRunId, $0.parentStep, $0.title) = ("r", "check", "Check web") }
    let rows = Timeline.rows(
      run: parent,
      steps: [
        step("load", "step", at(0), at(0)),
        step("switch", "step", at(0), at(0)),
        step("triage", "agent", at(0), at(3)) { $0.threadId = "t1" },
        step("review-a", "agent", at(3), at(5)),
        step("review-b", "agent", at(3), at(6)),
        step("record", "step", at(6), at(6)),
        step("check/start", "step", at(6), at(6)),
        step("check", "wait", at(6), at(8)),
        step("build", "step", at(8), at(9)),
        step("publish", "step", at(9), at(9)) { ($0.status, $0.detail) = ("failed", "503") },
      ], children: [child], now: date(at(10)))
    let told = rows.map { row in
      switch row {
      case .quick(let steps): "quick:\(steps.map(\.name).joined(separator: ","))"
      default: "\(row.beats[0].kind):\(row.beats[0].name)\(row.beats[0].parallel ? ":parallel" : "")"
      }
    }
    #expect(
      told == [
        "quick:load,switch", "agent:triage", "agent:review-a:parallel", "agent:review-b:parallel", "quick:record", "run:check", "step:build",
        "step:publish",
      ])
    #expect(rows.flatMap(\.beats).first { $0.kind == "run" }?.childRun?.title == "Check web")
    let feed = Timeline.feed(rows)
    #expect(
      feed.map { row in
        if case .quick = row { return "quick" }
        return row.beats.map(\.name).joined(separator: "+")
      } == ["quick", "triage", "review-a+review-b", "quick", "check", "build", "publish"])
    func focus(_ status: RunStatus, _ questions: [String] = []) -> String? {
      Timeline.focus(feed, status: status, ended: status == .completed, questions: questions)
    }
    #expect(focus(.waiting, ["approve"]) == "question:approve")
    #expect(focus(.paused) == "step:publish")
    #expect(focus(.completed) == "end")
    #expect(focus(.running) == "step:publish")
    #expect(Timeline.pausedBeat(feed, status: .paused)?.name == "publish")
    // A failure the workflow caught, with the run going on after it, is not where it paused.
    let caught = Timeline.feed(
      Timeline.rows(
        run: run("r") { $0.startedAt = at(0) },
        steps: [
          step("lint", "agent", at(0), at(2)) { ($0.status, $0.detail) = ("failed", "timed out") },
          step("build", "agent", at(2), at(4)),
        ], children: [], now: date(at(10))))
    #expect(Timeline.pausedBeat(caught, status: .paused) == nil)
    #expect(Timeline.focus(caught, status: .paused, ended: false, questions: []) == "pause")
  }

  @Test func keepsInvokedRunsTheListHasDropped() {
    let parent = run("r") { ($0.status, $0.endedAt) = (.completed, at(5)) }
    let old = run("old") { ($0.parentRunId, $0.parentStep, $0.status) = ("r", "a", .completed) }
    var stale = run("now") { ($0.parentRunId, $0.parentStep) = ("r", "b") }
    var live = stale
    live.status = .completed
    stale.status = .running
    let node = RunGroups(workflows: [], runs: [parent, live], questions: []).everyNode[0]
    #expect(node.invoked(with: [old, stale]).map(\.id) == ["old", "now"])
    #expect(node.invoked(with: [old, stale]).map(\.status) == [.completed, .completed])
  }

  @Test func tellsAnAgentsWordsApartFromTheFacts() {
    #expect(AgentSummary(result: "Fixed in one line.", said: nil).said == "Fixed in one line.")
    #expect(AgentSummary(result: "Fixed in one line.", said: nil).facts.isEmpty)
    let summary = AgentSummary(
      result: ["kind": "bug", "reproduced": true, "surfaces": ["web", "desktop"], "prUrl": .null], said: "Reproduced on main.")
    #expect(summary.said == "Reproduced on main.")
    #expect(
      summary.facts == [
        .init(label: "kind", value: "bug"), .init(label: "reproduced", value: "yes"), .init(label: "surfaces", value: "web, desktop"),
      ])
  }

  @Test func saysWhatAStepIsAt() {
    let beat = Timeline.rows(
      run: run("r"), steps: [step("tree", "queue", at(0), nil) { $0.ahead = 2 }], children: [], now: date(at(1))
    ).flatMap(\.beats)[0]
    #expect(StepWords(beat, child: nil, asks: false, agent: nil, now: date(at(1))).verb == "queued, 2 ahead")
    let answered = Timeline.rows(
      run: run("r"),
      steps: [step("ship", "ask", at(0), at(2)) { $0.result = ["choice": "Yes", "answeredBy": "Phone"] }], children: [], now: date(at(3))
    ).flatMap(\.beats)[0]
    #expect(StepWords(answered, child: nil, asks: false, agent: nil, now: date(at(3))).aside == "Phone said Yes")
  }

  // Two clients can share a name, so only the session says whose answer it was.
  @Test func knowsYourOwnAnswerBySession() throws {
    let answer = try #require(Answer(["choice": "Yes", "answeredBy": "Chrome", "answeredBySession": "one"]))
    #expect(answer.said(to: "one") == "You said")
    #expect(answer.said(to: "two") == "Chrome said")
    #expect(answer.said(to: nil) == "Chrome said")
  }
}

@Suite struct QuestionTests {
  @Test func readsTheTitleChoicesAndBody() {
    let view = QuestionView(question("r", ["title": "Ship it?", "choices": ["yes", 2], "data": ["body": "Diff is small."]]))
    #expect(view == QuestionView(title: "Ship it?", choices: [.init(value: "yes")], body: "Diff is small."))
    #expect(QuestionView(question("r", .null)) == QuestionView(title: "approve"))
  }

  @Test func readsWhatEachChoiceDoesAndOnlyWebLinks() {
    let view = QuestionView(
      question(
        "r",
        [
          "title": "Build this?", "choices": ["Yes", "No"],
          "choiceDetails": [["value": "No", "description": "It is closed", "requireReason": true]],
          "links": [
            ["label": "The request", "url": "https://example.com/1"], ["label": "Script", "url": "javascript:alert(1)"],
            ["label": "Broken", "url": "not a url"], ["label": " ", "url": "https://example.com/2"],
          ],
        ]))
    #expect(
      view
        == QuestionView(
          title: "Build this?", choices: [.init(value: "Yes"), .init(value: "No", description: "It is closed", requireReason: true)],
          links: [.init(label: "The request", url: "https://example.com/1")]))
  }
}

@Suite struct WordingTests {
  @Test func readsARepliesFirstSentenceAsPlainWords() {
    let cases: [(String, String)] = [
      ("## Done\n\nI added `clamp` next to **sum**. Tests pass.", "I added clamp next to sum."),
      ("- See [the issue](https://x.test/2) first", "See the issue first"),
      ("See [the issue](https://example.com/file(test)). Fixed.", "See the issue."),
      (#"Check [docs](<https://example.com/a(b)>) and [fn](https://example.com/foo(bar(1)) "title"). Next."#, "Check docs and fn."),
      ("_italic_ __bold__ *italic* **bold** (_nested_) **yes**_now_.", "italic bold italic bold (nested) yesnow."),
      ("Fixed **`foo_bar`** and _see `x`_ now.", "Fixed foo_bar and see x now."),
      ("#4512 is merged.\nTests pass.", "#4512 is merged."),
      ("Ran `vp test run a.ts b.ts` and `echo hi! done` once. More.", "Ran vp test run a.ts b.ts and echo hi! done once."),
      ("> ## Summary\n\nAll good.", "All good."),
      ("####### Seven hashes.\nok.", "####### Seven hashes."),
      ("我修复了这个错误。测试全部通过。", "我修复了这个错误。"),
      ("「修正しました。」テストも通ります。", "「修正しました。」"),
      (#"I set the flag to "on." Tests pass."#, #"I set the flag to "on.""#),
      ("He asked “Why?” She smiled.", "He asked “Why?”"),
      ("Renamed it to ‘draft.’ Tests pass.", "Renamed it to ‘draft.’"),
      (#"Split on "." and "?" only. Tests pass."#, #"Split on "." and "?" only."#),
    ]
    for (text, line) in cases { #expect(Wording.oneLine(text) == line, "\(text)") }
  }

  @Test func cutsWhatWasSaidAtAParagraph() {
    let first = "Reproduced on main."
    let rest = "The fix normalizes line endings before it splits the reply."
    #expect(Wording.saidStart("\(first)\n\n\(rest)", limit: 30) == first)
    #expect(Wording.saidStart("\(first)\r\n\r\n\(rest)", limit: 30) == first)
    #expect(Wording.saidStart("\(first)\r\r\(rest)", limit: 30) == first)
  }

  @Test func keepsASkinToneWithItsEmoji() {
    let said = String(repeating: "字", count: 8) + "👍🏽" + String(repeating: "字", count: 40)
    #expect(Wording.saidStart(said, limit: 10) == String(repeating: "字", count: 8) + "…")
  }

  @Test func writesTimesAsT3Does() {
    #expect(Wording.duration(0.45) == "450ms")
    #expect(Wording.duration(9.7) == "9.7s")
    #expect(Wording.duration(59.5) == "1m 0s")
    #expect(Wording.duration(3600) == "1h")
    #expect(Wording.duration(3725) == "1h 2m 5s")
    #expect(Wording.stepTime(12) == "12s")
  }

  @Test func readsOnlyT3sRunLinks() {
    #expect(RunLink.read(URL(string: "/workflows?env=e1&run=r1")!)?.run == "r1")
    #expect(RunLink.read(URL(string: "/workflows?env=e1")!) == nil)
    #expect(RunLink.read(URL(string: "https://example.com/workflows?env=e1&run=r1")!) == nil)
  }
}

struct NeedsYouTests {
  private func node(_ id: String, asked: String, kind: String? = nil) -> RunNode {
    RunNode(run: WorkflowRun(id: id), questions: [WorkflowQuestion(runId: id, name: "ok", kind: kind, askedAt: asked)])
  }

  @Test func theQueueIsOldestFirstAndKeepsAnsweredRowsInPlace() {
    let open = [node("b", asked: "2"), node("c", asked: "3")]
    let answered = [node("a", asked: "1")]
    #expect(NeedsYou.queue(open, answered: answered, kind: nil, newestFirst: false).map(\.id) == ["a", "b", "c"])
    #expect(NeedsYou.queue(open, answered: answered, kind: nil, newestFirst: true).map(\.id) == ["c", "b", "a"])
  }

  @Test func anAnsweredRunKeepsItsPlaceOnceItsQuestionIsGone() {
    let gone = RunNode(run: WorkflowRun(id: "a", updatedAt: "9"))
    let asked = ["a": WorkflowQuestion(runId: "a", name: "ok", askedAt: "1")]
    let rows = NeedsYou.queue([node("b", asked: "2")], answered: [gone], asked: asked, kind: nil, newestFirst: false)
    #expect(rows.map(\.id) == ["a", "b"])
  }

  @Test func aKindNarrowsTheQueue() {
    let open = [node("a", asked: "1", kind: "merge"), node("b", asked: "2")]
    #expect(NeedsYou.queue(open, answered: [], kind: "merge", newestFirst: false).map(\.id) == ["a"])
  }

  @Test func answeringMovesOnThenBack() {
    let queue = ["a", "b", "c"]
    #expect(NeedsYou.next(queue, after: "a") { $0 != "a" } == "b")
    #expect(NeedsYou.next(queue, after: "c") { $0 == "a" } == "a")
    #expect(NeedsYou.next(queue, after: "b") { _ in false } == nil)
  }

  @Test func movingSkipsAnsweredRowsAndStopsAtTheEnds() {
    let queue = ["a", "b", "c"]
    #expect(NeedsYou.step(queue, from: "a", by: 1) { $0 != "b" } == "c")
    #expect(NeedsYou.step(queue, from: "c", by: 1) { _ in true } == "c")
    #expect(NeedsYou.step(queue, from: nil, by: -1) { _ in true } == "c")
  }
}

struct DefinitionTests {
  @Test func aNewFileIsTypeScript() {
    #expect(DefinitionFiles.fileName(" release ") == "release.ts")
    #expect(DefinitionFiles.fileName("release.mjs") == "release.mjs")
    #expect(DefinitionFiles.fileName("  ") == nil)
  }

  @Test func anUntouchedDraftFollowsTheFileAndAnEditedOneIsWarned() {
    var draft = DefinitionDraft(baseline: "a", text: "a")
    draft.read("b")
    #expect(draft == DefinitionDraft(baseline: "b", text: "b"))
    draft.text = "mine"
    draft.read("c")
    #expect(draft.isStale && draft.text == "mine")
    draft.read("mine")
    #expect(!draft.isStale && !draft.isDirty)
  }
}
