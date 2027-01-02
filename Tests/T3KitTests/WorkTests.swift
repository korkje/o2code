import Foundation
import Testing

@testable import T3Kit

@Suite struct WorkTests {
  private func entry(_ id: String, _ item: JSON, run: String = "r1", ordinal: Double = 0) -> JSON {
    .object(["id": .string(id), "runId": .string(run), "ordinal": .number(ordinal), "status": "completed"].merging(item.object ?? [:]) { $1 })
  }
  private func work(_ item: JSON) throws -> Work { try #require(Entry(entry("e", item))?.work) }
  private func command(_ text: String, _ more: [String: JSON] = [:]) throws -> Work {
    try work(.object(["type": "command_execution", "input": .string(text), "exitCode": 0].merging(more) { $1 }))
  }
  private func tool(_ name: String, _ input: JSON = [:], _ more: [String: JSON] = [:]) throws -> Work {
    try work(.object(["type": "dynamic_tool", "toolName": .string(name), "input": input].merging(more) { $1 }))
  }

  @Test func namesEachStep() throws {
    #expect(try command("/bin/zsh -lc 'git status'").label == "git status")
    #expect(try command("git push", ["description": "Push the branch", "exitCode": 1]).label == "Failed · Push the branch")
    #expect(try command("git push", ["description": "Push the branch", "status": "failed", "exitCode": .null]).label == "Failed · Push the branch")
    #expect(try !command("cat notes", ["status": "completed", "exitCode": .null, "outputIndicatesFailure": true]).failed)
    #expect(try command("git push", ["description": "Push the branch", "status": "running", "exitCode": .null]).live == "Running · Push the branch")
    #expect(try command("cd src && FOO=1 sudo -n pnpm test", ["status": "running", "exitCode": .null]).live == "Running pnpm")
    #expect(try tool("Read", ["file_path": "/p/src/a.swift"]).label == "Read /p/src/a.swift")
    #expect(Work.short("Read /p/src/a.swift", in: "/p") == "Read src/a.swift")
    #expect(try tool("Skill", ["skill": "run"]).label == "Skill: run")
    #expect(try work(["type": "file_change", "changes": [["path": "a.ts", "operation": "modify"]]]).label == "Edited a.ts")
    #expect(try work(["type": "file_change", "changes": [["path": "a.ts"], ["path": "b.ts"], ["path": "c.ts"]]]).label == "a.ts +2 more")
  }

  @Test func knowsT3CodesOwnTools() throws {
    #expect(try tool("mcp__t3-code__t3_thread_send").label == "Sent to a T3 thread")
    #expect(try tool("t3-code.delegate_task", [:], ["status": "running"]).label == "Delegating a child task")
    #expect(try tool("mcp__t3-code__preview_act", ["action": "click"]).label == "Clicked in the preview browser")
    #expect(try tool("mcp__other__delegate_task").action == .other)
  }

  @Test func showsWhatAnAgentSaidMidway() throws {
    let output: JSON = ["sentMessage": "Here is the draft."]
    let said = try #require(Entry(entry("s", ["type": "dynamic_tool", "toolName": "mcp__t3-code__send_to_user", "output": output])))
    #expect(said.content == .assistant("Here is the draft.") && said.isShownMidway && said.work == nil)
    let going = try #require(Entry(entry("s", ["type": "dynamic_tool", "toolName": "mcp__t3-code__send_to_user", "output": output, "status": "running"])))
    #expect(!going.isShownMidway && going.work != nil)
  }

  @Test func findsTheProgramInACommand() {
    #expect(Program.name(in: "timeout 10 python3 x.py") == "python3")
    #expect(Program.name(in: "# note\n/usr/bin/git log") == "git")
    #expect(Program.name(in: "X=$(date) && ls") == nil)
    #expect(Program.name(in: "cd a") == nil)
  }

  @Test func tellsSeveralStepsInALine() throws {
    let run = try command("ls"), thought = try work(["type": "reasoning", "text": "Hm."])
    let read = try tool("Read", ["file_path": "/a"]), web = try work(["type": "web_search", "patterns": ["x"]])
    let edit = try work(["type": "file_change", "changes": [["path": "a"]]])
    #expect(Work.summary([run, run, thought, run, run, read]) == "Ran 4 commands and read 1 file")
    #expect(Work.summary([read, read, try tool("Read", ["file_path": "/b"])]) == "Read 2 files")
    // Two kinds are told, the ones that say most, and the rest are counted.
    #expect(Work.summary([web, read, run, edit]) == "Ran 1 command, changed 1 file, and performed 2 other actions")
    #expect(Work.summary([thought]) == "Thought" && Work.summary([thought, thought]) == "Thought (×2)")
    let linear = try tool("mcp__linear__get", [:], ["toolSource": ["key": "l", "name": "Linear", "kind": "integration"]])
    #expect(Work.summary([run, linear, linear]) == "Used Linear integration and ran 1 command")
    let sent = try tool("mcp__t3-code__t3_thread_send")
    #expect(Work.summary([sent, sent]) == "Sent 2 messages")
    #expect(Work.symbol([run, thought, run]) == .command && Work.symbol([run, read]) == .mixed && Work.symbol([thought]) == .thought)
  }

  @Test func readsThoughtsInALine() {
    #expect(Thought.now("**First**\n\nSome text.\n\n**Then this**\n\nMore.") == "Then this")
    #expect(Thought.now("I should `look` at [it](x). Then more.") == "I should look at it.")
    #expect(Thought.line("- one\n- **two**") == "one two")
  }

  // MARK: Turns

  private func detail(_ items: [JSON], runs: [JSON]) -> ThreadDetail {
    var detail = ThreadDetail()
    _ = detail.apply(["kind": "snapshot", "projection": [
      "runs": .array(runs), "visibleTurnItems": .array(items.map { ["visibility": "local", "item": $0] }),
    ]])
    return detail
  }
  private func run(_ status: String, _ ordinal: Double = 1, ended: Bool = true) -> JSON {
    ["id": .string("r\(Int(ordinal))"), "ordinal": .number(ordinal), "status": .string(status), "startedAt": "2026-01-01T00:00:00Z",
     "completedAt": ended ? "2026-01-01T00:02:14Z" : .null]
  }
  private func kinds(_ detail: ThreadDetail) -> [String] {
    Transcript.blocks(detail).map { block in
      switch block {
      case .user: "user"
      case .work(let stretch): stretch.fold ?? "work"
      case .live(_, let entries): "live \(entries.count)"
      case .working: "working"
      case .answer: "answer"
      case .notice: "notice"
      case .error: "error"
      default: "other"
      }
    }
  }
  private var question: JSON { entry("q", ["type": "user_message", "text": "Do it"], ordinal: 1) }
  private func ran(_ id: String, _ ordinal: Double, _ status: String = "completed", code: JSON = 0) -> JSON {
    entry(id, ["type": "command_execution", "input": "ls", "status": .string(status), "exitCode": code], ordinal: ordinal)
  }
  private func said(_ id: String, _ ordinal: Double) -> JSON { entry(id, ["type": "assistant_message", "text": "Words"], ordinal: ordinal) }

  @Test func showsWhatARunningTurnIsAt() {
    let now = [run("running", ended: false)]
    #expect(kinds(detail([question], runs: now)) == ["user", "working", "live 0"])
    #expect(kinds(detail([question, ran("a", 2), said("b", 3), ran("c", 4), ran("d", 5, "running", code: .null)], runs: now)) == ["user", "working", "work", "answer", "live 2"])
    // A step that went wrong is told with the others, and the agent thinks about it.
    #expect(kinds(detail([question, ran("a", 2), ran("b", 3, code: 1)], runs: now)) == ["user", "working", "work", "live 0"])
  }

  @Test func foldsAFinishedTurnOnce() {
    let compaction = entry("c", ["type": "compaction", "beforeTokenCount": 372_000, "afterTokenCount": 25_800], ordinal: 3)
    let done = detail([question, ran("a", 2), compaction, said("b", 4), ran("d", 5), said("e", 6)], runs: [run("completed")])
    #expect(kinds(done) == ["user", "Worked for 2m 14s", "notice", "answer"])
    let notice = Transcript.blocks(done)[2]
    guard case .notice(let entry) = notice, case .notice(let text) = entry.content else { return #expect(Bool(false)) }
    #expect(text == "Context compacted (372K → 25.8K tokens)")
  }

  @Test func keepsAStoppedTurnOpenUntilTheNext() {
    let items = [question, ran("a", 2), said("b", 3), ran("c", 4)]
    #expect(kinds(detail(items, runs: [run("interrupted")])).prefix(4) == ["user", "work", "answer", "work"])
    let next = entry("q2", ["type": "user_message", "text": "Go on"], run: "r2", ordinal: 5)
    let after = detail(items + [next], runs: [run("interrupted"), run("completed", 2)])
    #expect(kinds(after) == ["user", "You stopped after 2m 14s", "answer", "user"])
  }

  @Test func groupsStepsBetweenRemarks() {
    let entries = detail([ran("a", 1), ran("b", 2), said("c", 3), ran("d", 4)], runs: [run("completed")]).entries
    #expect(Stretch(id: "s", entries: entries).rows == [.steps(Array(entries[0...1])), .other(entries[2]), .steps([entries[3]])])
  }

  @Test func showsWhatAStepDid() {
    #expect(EntryDetail.text(["type": "dynamic_tool", "input": ["b": 1, "a": "x"], "output": ["content": [["type": "text", "text": "Done"]]]]) == "a: x\nb: 1\n\nDone")
    #expect(EntryDetail.text(["type": "file_change", "oldStr": "a", "newStr": "b\nc"]) == "-a\n+b\n+c")
    #expect(EntryDetail.text(["type": "command_execution"]) == "No output")
  }
}
