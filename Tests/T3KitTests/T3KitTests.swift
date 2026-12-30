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
      try row("old", [:]), try row("new", ["createdAt": "2026-02-01T00:00:00Z"]), try row("dragged", ["activeOrderKey": "a"]),
      try row("pin", ["pinnedAt": "2026-01-01T00:00:00Z"]), try row("done", ["settledOverride": "settled"]),
      try row("later", ["snoozedUntil": "2026-07-01T00:00:00Z"]), try row("woken", ["snoozedUntil": "2026-05-01T00:00:00Z", "activeOrderKey": "b"]),
      try row("child", ["lineage": ["relationshipToParent": "subagent"]]), try row("gone", ["archivedAt": "2026-01-01T00:00:00Z"]),
    ], now: now)
    #expect(shelves.active.map(\.id) == ["new", "old", "dragged", "woken"])
    #expect(shelves.pinned.map(\.id) == ["pin"])
    #expect(shelves.settled.map(\.id) == ["done"])
    #expect(shelves.snoozed.map(\.id) == ["later"])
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

  @Test func offersTheChoicesOfAnApproval() throws {
    let request = try #require(try thread("approval").pending.first)
    guard case .approval(let kind, let prompt, let reason, let decisions) = request.kind else { return #expect(Bool(false)) }
    #expect(kind == "command" && prompt == "pnpm db:migrate" && reason == "The migration changes the database.")
    #expect(decisions.map(\.id).contains("accept") && decisions.map(\.id).contains("decline"))
  }

  @Test func offersTheOptionsOfAQuestion() throws {
    let request = try #require(try thread("question").pending.first)
    guard case .questions(let questions) = request.kind else { return #expect(Bool(false)) }
    #expect(questions.first?.options.map(\.label) == ["Latest edit", "Keep both"])
  }

  @Test func foldsAFinishedTurnIntoWorkAndAnswer() throws {
    let blocks = Transcript.blocks(try thread("finished"))
    let kinds = blocks.map { block in
      switch block {
      case .user: "user"
      case .work: "work"
      case .answer: "answer"
      case .plan: "plan"
      case .changes: "changes"
      case .error: "error"
      case .notice: "notice"
      }
    }
    #expect(kinds == ["user", "work", "answer", "changes"])
    guard case .work(_, let entries, let duration, let isRunning) = blocks[1] else { return #expect(Bool(false)) }
    #expect(!isRunning && (duration ?? 0) > 1)
    #expect(entries.contains { $0.content == .command("rg -n 'sendEdit' src", output: nil, exitCode: 0) })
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
