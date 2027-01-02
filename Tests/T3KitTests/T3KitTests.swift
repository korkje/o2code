import Foundation
import Testing

@testable import T3Kit

/// Frames recorded from a real T3 server (dev/seed.sh with the fake agent).
func frames(_ name: String) throws -> [JSON] {
  let url = try #require(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "jsonl"))
  return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { try JSON.parse(String($0)) }
}

func thread(_ name: String) throws -> ThreadDetail {
  var detail = ThreadDetail()
  for frame in try frames(name) { #expect(detail.apply(frame) == .applied) }
  return detail
}

@Suite struct JSONTests {
  @Test func readsWhatFoundationReads() throws {
    let text = #"{"a":[1,-2.5e3,true,null,"x\n\"\u00e6\ud83d\ude00\\/"],"b":{},"c":[],"æ":"😀"}"#
    let ours = try JSON.parse(text)
    let theirs = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
    let back = try #require(JSONSerialization.jsonObject(with: Data(ours.serialized().utf8)) as? NSDictionary)
    #expect(theirs == back)
    #expect(ours["a"]?.array?.last?.string == "x\n\"æ😀\\/")
  }

  @Test(arguments: ["", "{", "[1,]", "tru", "\"abc", "{\"a\" 1}", "1 2", "\"\\x\""])
  func rejectsBrokenText(_ text: String) { #expect(throws: (any Error).self) { try JSON.parse(text) } }

  @Test func loneSurrogateDoesNotSwallowText() throws {
    #expect(try JSON.parse(#""\ud83d after""#).string == "\u{FFFD} after")
  }
}

@Suite struct PairingTests {
  @Test(arguments: [
    "http://127.0.0.1:3773/pair#token=ABC", " http://127.0.0.1:3773/pair?token=ABC\n",
    "t3code://pair?pairingUrl=http%3A%2F%2F127.0.0.1%3A3773%2Fpair%23token%3DABC",
    "https://app.t3.codes/pair?host=http%3A%2F%2F127.0.0.1%3A3773#token=ABC",
  ])
  func readsEveryKindOfLink(_ link: String) throws {
    let parsed = try #require(Pairing.parse(link))
    #expect(parsed.credential == "ABC")
    #expect(parsed.server.base.host() == "127.0.0.1" && parsed.server.base.port == 3773)
  }

  @Test(arguments: ["", "hello", "http://127.0.0.1:3773/pair", "ftp://x/pair#token=A"])
  func rejectsOtherText(_ text: String) { #expect(Pairing.parse(text) == nil) }
}

@Suite struct ShellTests {
  @Test func readsStatusesFromARealSnapshot() throws {
    var shell = Shell()
    for frame in try frames("shell") { shell.apply(frame) }
    func status(_ title: String) -> ThreadSummary.Status? { shell.threads.values.first { $0.title == title }?.status }
    #expect(shell.projects.map(\.title).sorted() == ["fieldnotes", "harbor"])
    #expect(status("Rate limit the public search endpoint") == .approval)
    #expect(status("Decide how conflicts resolve") == .question)
    #expect(status("Fix the flaky checkout test") == .failed)
    #expect(status("Sync offline edits on reconnect") == .ready)
  }

  @Test func ignoresReplaysOlderThanTheSnapshot() throws {
    var shell = Shell()
    for frame in try frames("shell") { shell.apply(frame) }
    let id = try #require(shell.threads.keys.first)
    shell.apply(["kind": "thread.removed", "sequence": 0, "threadId": .string(id)])
    #expect(shell.threads[id] != nil)
    shell.apply(["kind": "thread.removed", "sequence": 999_999, "threadId": .string(id)])
    #expect(shell.threads[id] == nil)
  }

  @Test func sortsThreadsIntoShelves() throws {
    func row(_ id: String, _ more: [String: JSON]) throws -> ThreadSummary {
      try #require(ThreadSummary(.object(["id": .string(id), "projectId": "p", "createdAt": "2026-01-01T00:00:00Z"].merging(more) { $1 })))
    }
    let now = try #require(JSON.parseDate("2026-06-01T00:00:00Z"))
    let shelves = ThreadShelves([
      try row("old", [:]), try row("new", ["createdAt": "2026-02-01T00:00:00Z"]), try row("dragged", ["activeOrderKey": .string(ThreadSummary.orderKey(now)), "activeOrderAt": "2026-03-01T00:00:00Z"]),
      try row("moved on", ["activeOrderKey": "0", "activeOrderAt": "2026-03-01T00:00:00Z", "latestRunCompletedAt": "2026-04-01T00:00:00Z"]),
      try row("busy", ["status": "running", "latestRunId": "r"]), try row("asks", ["status": "running", "latestRunId": "r", "pendingRuntimeRequest": ["kind": "command", "createdAt": "2026-01-01T00:00:00Z"]]),
      try row("pin", ["pinnedAt": "2026-01-01T00:00:00Z"]), try row("done", ["settledOverride": "settled"]),
      try row("later", ["snoozedUntil": "2026-07-01T00:00:00Z"]), try row("woken", ["snoozedUntil": "2026-05-01T00:00:00Z", "createdAt": "2025-01-01T00:00:00Z"]),
      try row("child", ["lineage": ["relationshipToParent": "subagent"]]), try row("step", ["lineage": ["workflowStep": true]]), try row("gone", ["archivedAt": "2026-01-01T00:00:00Z"]),
    ], now: now)
    #expect(shelves.active.map(\.id) == ["moved on", "dragged", "new", "asks", "old", "woken"])
    #expect(shelves.working.map(\.id) == ["busy"])
    // As T3 writes them.
    #expect(ThreadSummary.orderKey(Date(timeIntervalSince1970: 0)) == "0zzzzzzzzzzn")
    #expect(shelves.pinned.map(\.id) == ["pin"])
    #expect(shelves.settled.map(\.id) == ["done"])
    #expect(shelves.snoozed.map(\.id) == ["later"])
  }
}

@Suite struct RequestTests {
  private func threads(_ rows: [String: [String: JSON]]) -> [String: ThreadSummary] {
    var threads: [String: ThreadSummary] = [:]
    for (id, more) in rows {
      threads[id] = ThreadSummary(.object(["id": .string(id), "projectId": "p", "createdAt": "2026-01-01T00:00:00Z"].merging(more) { $1 }))
    }
    return threads
  }

  @Test func answeredSecretRequestsReadAsNotices() throws {
    func content(_ status: String) throws -> Entry.Content {
      try #require(Entry(["id": "s", "type": "secret_request", "label": "npm token", "secretStatus": .string(status)])).content
    }
    #expect(try content("pending") == .secret)
    #expect(try content("saved") == .notice("You gave the agent npm token"))
  }

  @Test func subagentApprovalReachesTheTopThread() {
    let rows = threads([
      "top": [:], "middle": ["lineage": ["relationshipToParent": "subagent", "parentThreadId": "top"]],
      "child": [
        "lineage": ["relationshipToParent": "subagent", "parentThreadId": "middle"], "status": "running",
        "pendingRuntimeRequest": ["kind": "command", "createdAt": "2026-01-01T00:00:00Z"],
      ],
    ])
    let top = ThreadSummary.passUpRequests(rows).first { $0.id == "top" }
    #expect(top?.status == .approval && top?.askingChildId == "child")
  }

  @Test(arguments: [("running", false), ("completed", true)])
  func onlyAnIdleParentPassesOnAQuestion(_ status: String, _ isPassedOn: Bool) {
    let rows = threads([
      "top": ["status": .string(status), "latestRunRequestedAt": "2026-01-03T00:00:00Z"],
      "child": [
        "lineage": ["relationshipToParent": "subagent", "parentThreadId": "top"], "status": "running",
        "pendingRuntimeRequest": ["kind": "user_input", "createdAt": "2026-01-02T00:00:00Z"],
      ],
    ])
    #expect((ThreadSummary.passUpRequests(rows).first { $0.id == "top" }?.askingChildId != nil) == isPassedOn)
  }

  @Test(arguments: [("2026-01-01T00:00:00Z", ThreadSummary.Shelf.snoozed), ("2026-01-03T00:00:00Z", .active)])
  func onlyANewQuestionEndsASnooze(_ asked: String, _ shelf: ThreadSummary.Shelf) throws {
    let row = try #require(threads(["a": [
      "snoozedAt": "2026-01-02T00:00:00Z", "snoozedUntil": "2027-01-01T00:00:00Z",
      "pendingRuntimeRequest": ["kind": "user_input", "createdAt": .string(asked)],
    ]])["a"])
    #expect(row.shelf(at: try #require(JSON.parseDate("2026-06-01T00:00:00Z"))) == shelf)
  }

  @Test func splitsAnApprovalPrompt() {
    #expect(ThreadDetail.prompt("make deploy\ncwd /prod") == ("make deploy", "/prod"))
    #expect(ThreadDetail.prompt("curl x\ncwd /a\nnetwork https x.dev") == ("curl x\nnetwork https x.dev", "/a"))
    #expect(ThreadDetail.prompt("cwd /a") == ("cwd /a", nil))
  }
}

@Suite struct CommandTests {
  @Test func launchTakesItsTitleFromTheFirstWrittenLine() {
    let request = Command.launch(
      projectId: "p", text: "   \nActual task\nmore", model: .init(agentId: "a", model: "m"), mode: .auto, isPlanning: false, inNewWorktree: false)
    #expect(request.payload["title"]?.string == "Actual task")
  }

  @Test func splitsMarkdownBetweenBlocksOnly() {
    // A list or quote may continue what came before the blank line, so it stays with it.
    let blocks = [
      "# Title\n\n", "Text\nmore\n\n- one\n\n- two\n\n  still two\n\n1. three\n\n", "**Bold** start\n\n",
      "```swift\na\n\nb\n~~~\n```\n\n> quote\n\n> more\n\n", "2026 was long\n\n", "| a |\n|---|\n| 1 |\n\n", "end",
    ]
    #expect(MarkdownChunks.split(blocks.joined()) == blocks)
    #expect(MarkdownChunks.split("```\nopen\n\nstill code") == ["```\nopen\n\nstill code"])
    #expect(MarkdownChunks.split("See [a].\n\n[a]: https://x.dev").count == 1)
    #expect(MarkdownChunks.split("") == [])
  }

  @Test func readsADiff() {
    let diff = Diff("""
      diff --git a/a.txt b/b c.txt
      similarity index 90%
      rename from a.txt
      rename to b c.txt
      --- a/a.txt
      +++ b/b c.txt
      @@ -1,2 +1,2 @@
       same
      --- old
      +new
      \\ No newline at end of file
      """)
    #expect(diff.files.map(\.path) == ["b c.txt"])
    #expect(diff.files.first?.lines.map(\.text) == ["@@ -1,2 +1,2 @@", "same", "-- old", "new"])
    #expect(diff.files.first?.added == 1 && diff.files.first?.removed == 1)
  }
}

@Suite struct ThreadTests {
  @Test func followsAStreamedAnswer() throws {
    let detail = try thread("streaming")
    let answers = detail.entries.compactMap { if case .assistant(let text) = $0.content { text } else { nil } }
    #expect(answers.count == 2)
    let last = try #require(detail.entries.last { if case .assistant = $0.content { true } else { false } })
    #expect(answers[1].hasPrefix("The sync queue now keeps") && answers[1].hasSuffix("stops at the first"))
    #expect(!last.isStreaming)
    #expect(detail.activeRun == nil)
  }

  @Test func noticesAGapInStreamedText() throws {
    var detail = try thread("streaming")
    let id = try #require(detail.entries.last { if case .assistant = $0.content { true } else { false } }?.id)
    let gap: JSON = ["kind": "text-delta", "sequence": 99_999, "target": "turn-item", "id": .string(id), "offset": 1_000_000, "chunk": "x"]
    #expect(detail.apply(gap) == .outOfStep)
  }

  private func row(_ id: String, _ ordinal: Int, run: String = "r", _ more: [String: JSON] = [:]) -> JSON {
    let item: [String: JSON] = ["id": .string(id), "type": "assistant_message", "runId": .string(run), "ordinal": .number(Double(ordinal)), "text": .string(id)]
    return ["visibility": "local", "item": .object(item.merging(more) { $1 })]
  }

  private func window(_ rows: [JSON], runs: [JSON] = [["id": "r", "status": "completed"]]) -> ThreadDetail {
    var detail = ThreadDetail()
    _ = detail.apply([
      "kind": "snapshot", "snapshotSequence": 1, "hasMoreHistory": true, "historyCursor": "c", "latestLocalTurnOrdinal": 4,
      "projection": ["visibleTurnItems": .array(rows), "runs": .array(runs)],
    ])
    return detail
  }

  @Test func putsAnOverlappingPageInOrder() {
    var detail = window([row("1", 1), row("3", 3), row("4", 4)])
    detail.add(HistoryPage(["items": .array([row("0", 0), row("1", 1), row("2", 2), row("3", 3)])]))
    #expect(detail.entries.map(\.id) == ["0", "1", "2", "3", "4"])
    #expect(detail.olderCursor == nil)
  }

  @Test func keepsALateEntryOfALoadedTurnOnly() {
    var detail = window([row("1", 1), row("3", 3)])
    for (sequence, late) in [row("2", 2), row("0", 0, run: "older")].enumerated() {
      _ = detail.apply(["kind": "event", "sequence": .number(Double(sequence + 2)), "event": ["type": "turn-item.updated", "payload": late["item"]!]])
    }
    #expect(detail.entries.map(\.id) == ["1", "2", "3"])
  }

  @Test func refusesTextThatOverlaps() {
    var detail = window([row("a", 1, ["text": "hello", "status": "running", "streaming": true])])
    func delta(_ sequence: Int, _ offset: Int) -> JSON {
      ["kind": "text-delta", "sequence": .number(Double(sequence)), "target": "turn-item", "id": "a", "offset": .number(Double(offset)), "chunk": "p"]
    }
    #expect(detail.apply(delta(2, 3)) == .outOfStep)
    #expect(detail.apply(delta(3, 5)) == .applied)
    #expect(detail.entries.first?.content == .assistant("hellop"))
  }

  @Test func holdsBackMessagesTheAgentDidNotGet() {
    let message: [String: JSON] = ["type": "user_message", "inputIntent": "queued_turn"]
    let detail = window(
      [row("waits", 1, run: "q", message), row("dropped", 2, run: "c", message), row("delivered", 3, run: "s", message)],
      runs: [["id": "q", "status": "queued"], ["id": "c", "status": "cancelled"], ["id": "s", "status": "cancelled", "startedAt": "2026-01-01T00:00:00Z"]])
    #expect(detail.visibleEntries.map(\.id) == ["delivered"])
  }

  @Test func listsWaitingMessagesInQueueOrder() {
    var detail = window([], runs: [
      ["id": "b", "status": "queued", "userMessageId": "mb", "queuePosition": 2, "ordinal": 1],
      ["id": "a", "status": "queued", "userMessageId": "ma", "queuePosition": 1, "ordinal": 2],
    ])
    for (sequence, id) in ["ma", "mb"].enumerated() {
      _ = detail.apply(["kind": "event", "sequence": .number(Double(sequence + 2)), "event": [
        "type": "message.updated", "payload": ["id": .string(id), "role": "user", "text": .string("text " + id)],
      ]])
    }
    #expect(detail.queued == [.init(id: "a", text: "text ma"), .init(id: "b", text: "text mb")])
  }

  @Test func offersTheChoicesOfAnApproval() throws {
    let request = try #require(try thread("approval").pending.first)
    guard case .approval(let approval) = request.kind else { return #expect(Bool(false)) }
    let (kind, prompt, folder, reason, decisions) = (approval.kind, approval.prompt, approval.folder, approval.reason, approval.decisions)
    #expect(kind == "command" && prompt == "pnpm db:migrate" && reason == "The migration changes the database.")
    #expect(folder?.hasSuffix("/harbor") == true)
    #expect(decisions.map(\.id).contains("accept") && decisions.map(\.id).contains("decline"))
  }

  @Test func offersTheOptionsOfAQuestion() throws {
    let request = try #require(try thread("question").pending.first)
    guard case .questions(let questions) = request.kind else { return #expect(Bool(false)) }
    #expect(questions.first?.options.map(\.label) == ["Latest edit", "Keep both"])
    #expect(questions.first?.fewest == 1 && questions.first?.most == .max)
  }

  @Test func foldsAFinishedTurnIntoWorkAndAnswer() throws {
    let blocks = Transcript.blocks(try thread("finished"))
    let kinds = blocks.map { block in
      switch block {
      case .user: "user"
      case .work: "work"
      case .answer: "answer"
      case .visual: "visual"
      case .plan: "plan"
      case .changes: "changes"
      case .error: "error"
      case .notice: "notice"
      case .resume: "resume"
      case .live: "live"
      case .working: "working"
      }
    }
    #expect(kinds == ["user", "work", "answer", "changes"])
    guard case .work(let stretch) = blocks[1] else { return #expect(Bool(false)) }
    #expect(stretch.fold?.hasPrefix("Worked for ") == true)
    #expect(stretch.entries.contains { $0.content == .command("rg -n 'sendEdit' src", output: nil, exitCode: 0) })
  }

  @Test func unwrapsShellCommands() {
    #expect(Entry.unwrapShell(#"/bin/zsh -lc "echo \"hi\" \\ there""#) == #"echo "hi" \ there"#)
    #expect(Entry.unwrapShell("bash -c 'ls -la'") == "ls -la")
    #expect(Entry.unwrapShell("git status") == "git status")
  }

  @Test func formatsDurations() {
    #expect([8, 134, 3780].map { Transcript.format(duration: $0) } == ["8s", "2m 14s", "1h 3m"])
  }
}

@Suite struct MoveTests {
  private let now = JSON.parseDate("2026-06-01T00:00:00Z")!

  private func row(_ id: String, _ more: [String: JSON] = [:], server: String = "") throws -> ThreadSummary {
    var thread = try #require(ThreadSummary(.object(["id": .string(id), "projectId": "p", "createdAt": "2026-01-01T00:00:00Z"].merging(more) { $1 })))
    thread.serverId = server
    return thread
  }

  /// The commands as `type id key`.
  private func steps(_ move: ThreadMove?) -> [String]? {
    move?.steps.map { step in
      let fields = step.command.request().payload
      return [fields["type"], fields["threadId"], fields["orderKey"]].compactMap { $0?.string }.joined(separator: " ")
    }
  }

  @Test func makesKeysLikeT3() {
    // Answers of T3's own function.
    #expect(OrderKey.between(nil, nil) == "n")
    #expect(OrderKey.between("n", nil) == "u")
    #expect(OrderKey.between("a", nil) == nil)
    #expect(OrderKey.between("b", "c") == "bn")
    #expect(OrderKey.between("c", "b") == nil)
    let order = ["a", "b", "c"]
    #expect(OrderKey.assign("b", in: order, keys: ["a": "f", "c": "h"], top: nil) { _ in true }.map(\.key) == ["g"])
    #expect(OrderKey.assign("b", in: order, keys: ["a": "f", "c": "h", "hidden": "g"], top: nil) { _ in true }.map(\.key) == ["gn"])
    #expect(OrderKey.assign("b", in: order, keys: [:], top: nil) { _ in true }.map(\.id) == order)
  }

  @Test func movesWithinTheActiveList() throws {
    let threads = try (1...4).map { try row("\($0)", ["createdAt": .string("2026-01-0\(5 - $0)T00:00:00Z")]) }
    let shelves = ThreadShelves(threads, now: now)
    #expect(shelves.active.map(\.id) == ["1", "2", "3", "4"])
    func move(_ from: Int, _ to: Int) -> ThreadMove? {
      ThreadMove(shelves.active[from], to: .active, at: to, shown: shelves, all: shelves, now: now) { _ in true }
    }
    #expect(move(1, 1) == nil)
    #expect(move(1, 2) == nil)
    #expect(try #require(move(0, 3)).applied(to: shelves).active.map(\.id) == ["2", "3", "1", "4"])
    #expect(try #require(move(3, 0)).applied(to: shelves).active.map(\.id) == ["4", "1", "2", "3"])
    let last = try #require(move(0, 4))
    #expect(last.applied(to: shelves).active.map(\.id) == ["2", "3", "4", "1"])

    // Once the server has the key, the order stands on its own.
    let key = try #require(last.steps.first?.command.request().payload["orderKey"])
    #expect(last.steps.count == 1)
    let after = ThreadShelves(Array(threads.dropFirst()) + [try row("1", ["activeOrderKey": key, "activeOrderAt": "2026-06-01T00:00:00Z"])], now: now)
    #expect(after.active.map(\.id) == ["2", "3", "4", "1"])
  }

  @Test func movesBetweenShelves() throws {
    let pinned = try row("pinned", ["pinnedAt": "2026-01-01T00:00:00Z", "pinOrderKey": "n"])
    let done = try row("done", ["settledOverride": "settled"]), later = try row("later", ["snoozedUntil": "2026-07-01T00:00:00Z"])
    let busy = try row("busy", ["status": "running", "latestRunId": "r"]), idle = try row("idle")
    let shelves = ThreadShelves([pinned, done, later, busy, idle], now: now)
    func move(_ thread: ThreadSummary, _ shelf: ThreadSummary.Shelf, _ index: Int = 0) -> [String]? {
      steps(ThreadMove(thread, to: shelf, at: index, shown: shelves, all: shelves, now: now) { _ in true })?.map { String($0.split(separator: " 0")[0]) }
    }
    #expect(move(idle, .pinned, 1) == ["thread.pin idle u"])
    #expect(move(idle, .settled) == ["thread.settle idle"])
    #expect(move(pinned, .active) == ["thread.unpin pinned", "thread.active.reorder pinned"])
    #expect(move(done, .active, 1) == ["thread.unsettle done", "thread.active.reorder done"])
    #expect(move(later, .active) == ["thread.unsnooze later", "thread.active.reorder later"])
    #expect(move(done, .settled) == nil)
    #expect(move(busy, .pinned) == nil)
    #expect(move(idle, .working) == nil)
    #expect(move(idle, .snoozed) == nil)
  }

  @Test func leavesThreadsOnServersOutOfReachAlone() throws {
    let threads = [try row("a", server: "here"), try row("b", server: "away"), try row("c", server: "here")]
    let shelves = ThreadShelves(threads, now: now)
    func move(_ thread: ThreadSummary, _ index: Int) -> ThreadMove? {
      ThreadMove(thread, to: .active, at: index, shown: shelves, all: shelves, now: now) { $0 == "here" }
    }
    #expect(move(threads[1], 0) == nil)
    #expect(move(threads[2], 0)?.steps.map(\.serverId) == ["here"])
  }
}

@Suite struct ProjectIcons {
  private func project(_ fields: String) throws -> Project {
    try #require(Project(try JSON.parse(Data(#"{"id":"p","title":"fieldnotes","workspaceRoot":"/p"\#(fields)}"#.utf8))))
  }

  @Test func readsTheChosenIcon() throws {
    #expect(try project("").icon == nil)
    #expect(try project(#","projectIcon":{"kind":"monogram","text":"tb","color":"teal"}"#).icon == .monogram("tb", .teal))
    #expect(try project(#","projectIcon":{"kind":"lucide","name":"bug","color":"red"}"#).icon == .lucide("bug", .red))
    #expect(try project(#","projectIcon":{"kind":"lucide","name":"bug","color":"red","monogramText":"at"}"#).icon == .monogram("at", .red))
    #expect(try project(#","projectIcon":{"kind":"emoji","emoji":"🐢"}"#).icon == .emoji("🐢"))
    #expect(try project(#","projectIcon":{"kind":"hologram"}"#).icon == nil)
  }

  @Test func showsThreadsWithoutAProject() throws {
    let scratch = try project(#","isScratch":true"#)
    #expect(scratch.title == "No project")
    #expect(scratch.icon == .noProject)
    #expect(try project(#","isScratch":true,"hasCustomTitle":true"#).title == "fieldnotes")
  }

  /// Servers say which folder it is, in the settings, before or after the projects.
  @Test func knowsTheHomeOfThreadsWithoutAProjectByItsFolder() {
    let snapshot: JSON = ["kind": "snapshot", "snapshot": ["snapshotSequence": 1, "projects": [
      ["id": "a", "title": "No project", "workspaceRoot": "/t3/scratch/"], ["id": "b", "title": "harbor", "workspaceRoot": "/dev/harbor"],
    ]]]
    var (before, after) = (Shell(), Shell())
    before.scratchRoot = "/t3/scratch"
    before.apply(snapshot)
    after.apply(snapshot)
    #expect(after.projects.map(\.isScratch) == [false, false])
    after.scratchRoot = "/t3/scratch"
    #expect(before.projects.map(\.isScratch) == [true, false])
    #expect(after.projects.map(\.isScratch) == [true, false])
    #expect(after.projects[0].icon == .noProject)
  }

  /// Answers from T3 Code's own functions.
  @Test(arguments: [
    ("fieldnotes", "FS", "emerald"),
    ("lighthouse", "LE", "sky"),
    ("No project", "NP", "yellow"),
    ("o2code", "O2", "purple"),
    ("web app", "WA", "lime"),
    ("my-cool-project", "MP", "teal"),
    ("Straße", "SE", "yellow"),
    ("ßeta", "SA", "fuchsia"),
    ("x", "XX", "indigo"),
    ("日本語 app", "日", "pink"),
    ("한국", "한", "lime"),
    ("é clair", "ÉC", "purple"),
    ("v2 api", "V2", "yellow"),
    ("app 2", "A2", "violet"),
    ("t3code", "T3", "teal"),
    ("  spaced  ", "SD", "gray"),
    ("___", "PR", "fuchsia"),
    ("ﬁnch", "FH", "sky"),
    ("ŁÓDŹ office", "ŁO", "amber"),
    ("a b c", "AC", "sky"),
  ])
  func makesUpTheSameLettersAndColour(name: String, letters: String, tint: String) {
    #expect(ProjectIcon.automatic(for: name) == .monogram(letters, ProjectIcon.Tint(rawValue: tint)!))
  }
}

@Suite struct Snoozing {
  let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Oslo")!
    return calendar
  }()
  let locale = Locale(identifier: "nb_NO")

  func list(_ now: String, _ presets: JSON? = nil) throws -> [SnoozeChoice] {
    SnoozeChoice.list(presets, now: try #require(JSON.parseDate(now)), calendar: calendar, locale: locale)
  }

  @Test func listsSoonestFirst() throws {
    // Wednesday 14:00 in Oslo.
    let menu = try list("2026-07-08T12:00:00.000Z")
    #expect(menu.map(\.label) == ["In 1 hour", "In 3 hours", "This evening", "Tomorrow", "Next week", "Indefinitely"])
    #expect(menu.map(\.time).prefix(4) == ["15:00", "17:00", "18:00", "09:00"])
    #expect(menu[4].until == JSON.parseDate("2026-07-13T07:00:00.000Z"))
    #expect(SnoozeChoice.isForever(menu[5].until))
  }

  @Test func leavesOutWhatHasPassedAndDoubles() throws {
    // Sunday 19:00: this evening is over, and Monday is tomorrow.
    let menu = try list("2026-07-12T17:00:00.000Z")
    #expect(menu.map(\.label) == ["In 1 hour", "In 3 hours", "Tomorrow", "Indefinitely"])
    #expect(try list("2026-07-08T12:00:00.000Z", []).map(\.id) == ["indefinite"])
  }

  @Test func countsFromTheClick() throws {
    let menu = try list("2026-07-08T12:00:00.000Z", [["kind": "after", "minutes": 90], ["kind": "at", "day": "wednesday", "time": "08:15"]])
    #expect(menu.map(\.label) == ["In 90 minutes", "Next Wednesday", "Indefinitely"])
    let later = try #require(JSON.parseDate("2026-07-08T12:10:00.000Z"))
    #expect(menu[0].wake(from: later) == later + 5400)
    #expect(menu[1].wake(from: later) == menu[1].until)
  }

  @Test func saysHowLongIsLeft() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect([30, 61, 3600, 7300, 90_000].map { SnoozeChoice.remaining(until: now + $0, now: now) } == ["1m", "1m", "1h", "3h", "2d"])
    #expect(SnoozeChoice.remaining(until: SnoozeChoice.never, now: now) == "∞")
  }
}

@Suite struct ThreadLinks {
  @Test(arguments: ["t3-thread://v2/env-1/thread:a%3Ab", "https://app.t3.codes/threads/env-1/thread%3Aa%253Ab", "t3-thread://v1/env-1/thread%3Aa%253Ab"])
  func reads(_ text: String) throws {
    #expect(ThreadLink(try #require(URL(string: text))) == ThreadLink(environmentId: "env-1", threadId: "thread:a%3Ab"))
  }

  @Test func writesWhatItReads() throws {
    let link = ThreadLink(environmentId: "env-1", threadId: "thread:a%3Ab")
    #expect(ThreadLink(link.url) == link)
    #expect(link.markdown(title: "Fix [the]\n *thing*") == #"[Fix \[the\] \*thing\*]("# + link.url.absoluteString + ")")
    #expect(ThreadLink(URL(string: "https://example.com/threads/a/b")!) == nil)
  }
}

@Suite struct Undoing {
  func types(_ commands: [Command]) -> [String] { commands.compactMap { $0.request().payload["type"]?.string } }

  @Test func putsAThreadBackWhereItWas() throws {
    let now = Date.now
    let plain = try #require(ThreadSummary(["id": "t", "projectId": "p", "unsettledAt": "2026-07-08T12:00:00.000Z", "activeOrderKey": "a1"]))
    #expect(types(plain.undo(settling: true)) == ["thread.unsettle", "thread.active.reorder"])
    #expect(plain.undo(settling: true)[0].request().payload["restoreUnsettledAt"]?.string == "2026-07-08T12:00:00.000Z")
    #expect(types(plain.undo(snoozing: true)) == ["thread.unsnooze"])

    let pinned = try #require(ThreadSummary(["id": "t", "projectId": "p", "pinnedAt": "2026-07-08T12:00:00.000Z", "pinOrderKey": "b2", "snoozedUntil": .date(now + 900), "snoozedAt": .date(now)]))
    #expect(types(pinned.undo(settling: true)) == ["thread.unsettle", "thread.pin", "thread.snooze"])
    #expect(pinned.undo(settling: true)[0].request().payload["restoreUnsettledAt"] == .null)
    #expect(types(pinned.undo(snoozing: true)) == ["thread.snooze"])
    #expect(types(pinned.undo(unpinning: true)) == ["thread.pin", "thread.snooze"])
  }
}

@Suite struct Quotes {
  func quote(_ part: String, of answer: String) throws -> Quote {
    try #require(Quote((answer as NSString).range(of: part), of: answer, environmentId: "env 1", threadId: "thread:a%3Ab", messageId: "m/1"))
  }

  @Test func writesWhatItReads() throws {
    let quote = try quote("én  ting & to", of: "Først\n\nén  ting & to, (så) mer")
    #expect(quote.text == "én  ting & to")
    #expect((quote.range, quote.prefix, quote.suffix) == (6..<18, "Først ", ", (så) mer"))
    #expect(quote.link.hasPrefix("t3-citation://v1/env%201/thread%3Aa%253Ab/m%2F1?text="))
    #expect(!quote.link.contains { " ()".contains($0) })
    #expect(Quote(link: quote.link) == quote)
    #expect(Quote(link: "t3-citation://v1/e/t/m?text=a+b%2Bc&start=0&end=5&prefix=&suffix=")?.text == "a b+c")
    #expect(quote.label == "én ting & to")
  }

  @Test func keepsWholeCharactersAround() throws {
    let quote = try quote("X", of: String(repeating: "👩‍👩‍👧", count: 20) + "X" + String(repeating: "👍🏽", count: 20))
    #expect(quote.prefix.utf16.count <= 32 && quote.prefix.allSatisfy { $0 == "👩‍👩‍👧" } && !quote.prefix.isEmpty)
    #expect(quote.suffix == String(repeating: "👍🏽", count: 8))
  }

  @Test func refusesWhatT3Would() {
    #expect(Quote(NSRange(location: 1, length: 2), of: "a  b", environmentId: "e", threadId: "t", messageId: "m") == nil)
    #expect(Quote(NSRange(location: 0, length: 8001), of: String(repeating: "a", count: 9000), environmentId: "e", threadId: "t", messageId: "m") == nil)
    #expect(Quote(link: "t3-citation://v1/e/t?text=a&start=0&end=1") == nil)
  }
}

@Suite struct GoingBack {
  /// Two finished turns, each with the checkpoint taken after it, and the one before the first.
  func detail(active: Bool = false, conversationOnly: Bool = false) throws -> ThreadDetail {
    var detail = ThreadDetail()
    let runs: [JSON] = [1, 2].map { ["id": .string("r\($0)"), "ordinal": .number(Double($0)), "status": .string(active && $0 == 2 ? "running" : "completed")] }
    let items: [JSON] = [1, 2].map {
      ["id": .string("u\($0)"), "type": "user_message", "runId": .string("r\($0)"), "ordinal": .number(Double($0 * 10)), "status": "completed", "text": "hello", "inputIntent": "turn_start"]
    }
    let checkpoints: [JSON] = [0, 1, 2].map {
      ["id": .string("c\($0)"), "scopeId": "s", "status": "ready", "appRunOrdinal": .number(Double($0)), "ordinalWithinScope": .number(Double($0)), "conversationOnly": .bool(conversationOnly)]
    }
    _ = detail.apply(["kind": "snapshot", "snapshotSequence": 1, "projection": [
      "runs": .array(runs), "visibleTurnItems": .array(items.map { ["visibility": "local", "item": $0] }), "checkpoints": .array(checkpoints), "checkpointScopes": [["id": "s", "kind": "root_run"]],
    ]])
    return detail
  }

  @Test func goesToTheStateBeforeTheMessage() throws {
    let detail = try detail()
    try #require(detail.entries.count == 2)
    #expect(detail.checkpoint(before: detail.entries[1])?.id == "c1")
    #expect(detail.checkpoint(before: detail.entries[0])?.id == "c0")
    #expect(detail.checkpoint(before: detail.entries[1])?.restoresFiles == true)
  }

  @Test func leavesARunningThreadAlone() throws {
    let detail = try detail(active: true)
    #expect(detail.entries.allSatisfy { detail.checkpoint(before: $0) == nil })
  }

  @Test func offersNoFilesWithoutASnapshotOfThem() throws {
    let detail = try detail(conversationOnly: true)
    let last = try #require(detail.entries.last)
    #expect(detail.checkpoint(before: last)?.restoresFiles == false)
  }

  @Test func asksAsT3Does() throws {
    let checkpoint = try #require(ThreadDetail.Checkpoint(["id": "c", "scopeId": "s"]))
    let rewind = Command.rewind(threadId: "t", checkpoint, restoringFiles: false).request().payload
    #expect(rewind["type"] == "checkpoint.rollback" && rewind["scopeId"] == "s" && rewind["checkpointId"] == "c" && rewind["restoreFiles"] == false)
    let side = Command.fork(threadId: "t", runId: nil, into: "n", title: nil, isSideChat: true).request().payload
    #expect(side["type"] == "thread.fork" && side["sourcePoint"]?["type"] == "latest_stable" && side["sideChat"] == true)
    let fork = Command.fork(threadId: "t", runId: "r", into: "n", title: "A fork", isSideChat: false).request().payload
    #expect(fork["sourcePoint"]?["runId"] == "r" && fork["sideChat"] == nil && fork["title"] == "A fork")
    let plan = Command.implement(threadId: "t", planId: "p", plan: "Do it").request().payload
    #expect(plan["sourcePlanRef"]?["planId"] == "p" && plan["text"] == "PLEASE IMPLEMENT THIS PLAN:\nDo it")
  }
}

@Suite struct Shortcuts {
  static func rule(_ command: String, _ key: String, when: JSON? = nil) -> JSON {
    var fields: [String: JSON] = ["command": .string(command), "shortcut": ["key": .string(key), "modKey": true, "metaKey": false, "ctrlKey": false, "shiftKey": false, "altKey": false]]
    fields["whenAst"] = when
    return .object(fields)
  }
  static let inTerminal: JSON = ["type": "identifier", "name": "terminalFocus"]
  static let notInTerminal: JSON = ["type": "not", "node": inTerminal]
  let rules = KeyRules([
    rule("terminal.new", "n", when: inTerminal), rule("chat.new", "n", when: notInTerminal),
    rule("off.mac", "m", when: ["type": "not", "node": ["type": "identifier", "name": "isMac"]]),
    rule("old", "u"), rule("new", "u"), rule("broken", "x", when: ["type": "later"]),
    rule("either", "e", when: ["type": "or", "left": inTerminal, "right": ["type": "identifier", "name": "isDesktop"]]),
  ])

  @Test func dependsOnWhereTheKeyboardIs() {
    let press = [KeyRules.Keys("n", command: true)]
    #expect(rules.command(for: press) { $0 == "terminalFocus" } == "terminal.new")
    #expect(rules.command(for: press) { _ in false } == "chat.new")
    #expect(rules.command(for: [.init("n")]) { _ in false } == nil)
    #expect(rules.command(for: [.init("e", command: true)]) { _ in false } == "either")
  }

  @Test func theLastRuleWins() {
    #expect(rules.command(for: [.init("u", command: true)]) { _ in false } == "new")
    #expect(rules.keys(for: "old").isEmpty && rules.keys(for: "new") == [.init("u", command: true)])
  }

  @Test func leavesOutWhatIsNotForAMacOrNotUnderstood() {
    #expect(rules.keys(for: "off.mac").isEmpty && rules.keys(for: "broken").isEmpty)
    #expect(rules.keys(for: "terminal.new") == [.init("n", command: true)])
  }

  @Test func triesTheOtherNamesOfAKey() {
    // ⌘Ø on a Norwegian keyboard is where ; is on an American one.
    let rules = KeyRules([Self.rule("a", ";")])
    #expect(rules.command(for: [.init("ø", command: true), .init(";", command: true)]) { _ in false } == "a")
  }
}

@Suite struct SenderTests {
  func message(_ more: [String: JSON]) throws -> Entry {
    try #require(Entry(.object(["id": "m", "type": "user_message", "text": "Hi", "createdBy": "user", "creationSource": "web"].merging(more) { $1 })))
  }

  @Test func tellsWhoSentAMessage() throws {
    #expect(try message([:]).sender == nil)
    let agent = try message(["createdBy": "agent", "creationSource": "mcp", "senderThreadId": "t"])
    #expect(agent.sender == .agent(threadId: "t", environmentId: nil, title: nil) && agent.isFolded)
    let linked = try message(["createdBy": "agent", "linkedSender": ["environmentId": "e", "threadId": "u", "title": "There"]])
    #expect(linked.sender == .agent(threadId: "u", environmentId: "e", title: "There"))
    #expect(try message(["scheduledTaskId": "s"]).sender == .schedule)
    let server = try message(["createdBy": "agent", "creationSource": "server"])
    #expect(server.sender == .t3Code && !server.isFolded)
  }

  @Test func takesTheOldMarkOfAScheduleOutOfTheText() throws {
    let old = try message(["createdBy": "agent", "text": "[Triggered by schedule task: Nightly]\n\nLook at it."])
    #expect(old.sender == .schedule && old.content == .user("Look at it.", attachments: []))
    // A person can write the same.
    #expect(try message(["text": "[Triggered by schedule task: Nightly]\n\nLook at it."]).sender == nil)
  }
}

@Suite struct BackgroundWorkTests {
  func thread(_ tasks: [JSON], _ id: String = "t", _ more: [String: JSON] = [:]) throws -> ThreadSummary {
    let json: [String: JSON] = ["id": .string(id), "projectId": "p", "latestRunId": "r", "status": "completed", "pendingBackgroundTasks": .array(tasks)]
    return try #require(ThreadSummary(.object(json.merging(more) { $1 })))
  }

  @Test func onlyWorkTheAgentWaitsForKeepsAThreadBusy() throws {
    for kind in ["command", "monitor"] {
      let left = try thread([["kind": .string(kind)]])
      #expect(left.status == .ready && left.shelf(at: .now) == .active)
      let awaited = try thread([["kind": .string(kind), "awaited": true]])
      #expect(awaited.status == .waiting && awaited.shelf(at: .now) == .working)
    }
    for kind in ["subagent", "background_task", "new to us"] { #expect(try thread([["kind": .string(kind)]]).status == .waiting) }
  }

  @Test func whatOnlyThePersonCanEndAsksForThem() throws {
    let task: JSON = ["kind": "command", "awaited": true, "needsUserAction": true, "needsUserActionAt": "2027-01-01T18:00:00.000Z"]
    let asks = try thread([task])
    #expect(asks.status == .question && asks.needsAction && asks.shelf(at: .now) == .active && asks.askedAt != nil)
    let question = try thread([task], "t", ["pendingRuntimeRequest": ["kind": "user_input", "createdAt": "2027-01-01T17:00:00.000Z"]])
    #expect(question.status == .question && !question.needsAction)
    // No agent can do it for the person, so a parent at work does not hide it.
    let child = try thread([task], "c", ["lineage": ["relationshipToParent": "subagent", "parentThreadId": "p"]])
    let parent = try thread([], "p", ["status": "running", "activityRunStatus": "running"])
    let marked = try #require(ThreadSummary.passUpRequests(["c": child, "p": parent]).first { $0.id == "p" })
    #expect(marked.status == .question && marked.needsAction && marked.askingChildId == "c")
  }
}

@Suite struct NoticeTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  func thread(_ id: String = "t", _ more: [String: JSON] = [:]) throws -> ThreadSummary {
    try #require(ThreadSummary(.object(["id": .string(id), "projectId": "p", "latestRunId": "r", "status": "idle"].merging(more) { $1 })))
  }
  func done(_ offset: Double) -> [String: JSON] { ["status": "completed", "latestRunCompletedAt": .date(now + offset)] }
  func asking(_ offset: Double) -> [String: JSON] { ["status": "waiting", "pendingRuntimeRequest": ["kind": "user_input", "createdAt": .date(now + offset)]] }

  @Test func tellsOnceWhenATurnIsDone() throws {
    var gate = NoticeGate()
    #expect(gate.observe([try thread("t", done(-9))], now: now).isEmpty)
    #expect(gate.observe([try thread("t", ["status": "running", "activityRunStatus": "running"])], now: now).isEmpty)
    #expect(gate.observe([try thread("t", done(1))], now: now).map(\.kind) == [.done])
    #expect(gate.observe([try thread("t", done(1))], now: now).isEmpty)
  }

  @Test func tellsAboutEveryNewQuestion() throws {
    var gate = NoticeGate()
    _ = gate.observe([try thread()], now: now)
    #expect(gate.observe([try thread("t", asking(1))], now: now).map(\.kind) == [.needsYou])
    #expect(gate.observe([try thread("t", asking(1))], now: now).isEmpty)
    #expect(gate.observe([try thread("t", asking(2))], now: now).map(\.kind) == [.needsYou])
  }

  @Test func staysQuietAboutStoppedSnoozedAndNewlySeenThreads() throws {
    var gate = NoticeGate()
    _ = gate.observe([try thread("a"), try thread("b")], now: now)
    let stopped = try thread("a", ["status": "interrupted", "latestRunCompletedAt": .date(now + 1)])
    let snoozed = try thread("b", done(1).merging(["snoozedAt": .date(now), "snoozedUntil": .date(now + 900)]) { $1 })
    #expect(gate.observe([stopped, snoozed, try thread("c", done(1))], now: now + 2).isEmpty)
  }

  @Test func staysQuietAboutATurnThePersonStoppedOrThatReportsNothing() throws {
    var gate = NoticeGate()
    _ = gate.observe([try thread("a"), try thread("b")], now: now)
    let stopped = try thread("a", done(1).merging(["latestRunStopRequested": true]) { $1 })
    let silent = try thread("b", done(1).merging(["latestRunQuiet": true]) { $1 })
    #expect(gate.observe([stopped, silent], now: now + 2).isEmpty)
  }

  // T3's "waits out the grace before notifying a wake's completion, and a final wake replaces it".
  @Test func waitsOutTheGraceForAWake() throws {
    var gate = NoticeGate()
    _ = gate.observe([try thread()], now: now)
    let wake = done(1).merging(["latestRunBackgroundWake": true]) { $1 }
    #expect(gate.observe([try thread("t", wake)], now: now).isEmpty)
    #expect(gate.releaseAt == now + 5)
    #expect(gate.observe([try thread("t", ["status": "running", "activityRunStatus": "running"])], now: now + 2).isEmpty)
    #expect(gate.releaseAt == nil)
    #expect(gate.observe([try thread("t", done(3))], now: now + 3).map(\.kind) == [.done])
    let later = done(4).merging(["latestRunBackgroundWake": true]) { $1 }
    #expect(gate.observe([try thread("t", later)], now: now + 4).isEmpty)
    #expect(gate.observe([try thread("t", later)], now: now + 9).map(\.kind) == [.done])
  }

  @Test func holdsAWakeWhileItsMonitorRuns() throws {
    var gate = NoticeGate()
    _ = gate.observe([try thread()], now: now)
    let monitor: JSON = ["kind": "monitor", "taskId": "m"]
    let held = done(1).merging(["latestRunBackgroundWake": true, "pendingBackgroundTasks": [monitor]]) { $1 }
    #expect(gate.observe([try thread("t", held)], now: now + 9).isEmpty)
    #expect(gate.releaseAt == nil)
  }
}
