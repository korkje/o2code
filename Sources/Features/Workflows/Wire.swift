import Foundation
import T3Kit

// What T3 sends about workflow runs (packages/contracts/src/workflow.ts), read leniently: a part a
// newer server adds or reshapes costs that part, never the list. Times stay as T3 writes them, ISO
// text in UTC, which sorts as it reads.

enum RunStatus: Hashable {
  case running, waiting, paused, completed, stopped, skipped, cancelled
  case other(String)

  init(_ text: String) {
    self =
      switch text {
      case "running": .running
      case "waiting": .waiting
      case "paused": .paused
      case "completed": .completed
      case "stopped": .stopped
      case "skipped": .skipped
      case "cancelled": .cancelled
      default: .other(text)
      }
  }
}

/// What a run is about: a pull request, an issue, a thread or a web address.
struct RunSubject: Hashable {
  var kind: String
  var key: String
  var address: JSON = .null
  var title = ""
  var url: String?

  init(kind: String, key: String, address: JSON = .null, title: String = "", url: String? = nil) {
    (self.kind, self.key, self.address, self.title, self.url) = (kind, key, address, title, url)
  }

  init?(_ json: JSON?) {
    guard let json, let kind = json["kind"]?.string, let key = json["key"]?.string else { return nil }
    self.init(kind: kind, key: key, address: json["address"] ?? .null, title: json["title"]?.string ?? "", url: json["url"]?.string)
  }
}

struct WorkflowRun: Hashable, Identifiable {
  var id: String
  var workflow = ""
  var version = 0
  var title = ""
  var status = RunStatus.running
  var detail: String?
  var result = JSON.null
  var pauses = 0
  var retired = false
  var resumesAt: String?
  var parentRunId: String?
  var parentStep: String?
  var tags: [String] = []
  var subject: RunSubject?
  var startedAt = ""
  var updatedAt = ""
  var endedAt: String?
}

extension WorkflowRun {
  init?(_ json: JSON) {
    guard let id = json["runId"]?.string else { return nil }
    let workflow = json["workflow"]?.string ?? ""
    self.init(
      id: id, workflow: workflow, version: json["version"]?.int ?? 0, title: json["title"]?.string ?? workflow,
      status: RunStatus(json["status"]?.string ?? ""), detail: json["detail"]?.string, result: json["result"] ?? .null,
      pauses: json["pauses"]?.int ?? 0, retired: json["retired"]?.bool ?? false, resumesAt: json["resumesAt"]?.string,
      parentRunId: json["parentRunId"]?.string, parentStep: json["parentStep"]?.string,
      tags: (json["tags"]?.array ?? []).compactMap(\.string), subject: RunSubject(json["subject"]),
      startedAt: json["startedAt"]?.string ?? "", updatedAt: json["updatedAt"]?.string ?? "", endedAt: json["endedAt"]?.string)
  }
}

struct WorkflowStep: Hashable {
  var name: String
  /// step, wait, agent, ask, sleep or queue.
  var kind = "step"
  /// running, completed or failed.
  var status = "completed"
  var attempts = 1
  var detail: String?
  var threadId: String?
  var environmentId: String?
  var result = JSON.null
  var said: String?
  var ahead: Int?
  var startedAt = ""
  var endedAt: String?
}

extension WorkflowStep {
  init?(_ json: JSON) {
    guard let name = json["name"]?.string else { return nil }
    self.init(
      name: name, kind: json["kind"]?.string ?? "step", status: json["status"]?.string ?? "completed",
      attempts: json["attempts"]?.int ?? 1, detail: json["detail"]?.string, threadId: json["threadId"]?.string,
      environmentId: json["environmentId"]?.string, result: json["result"] ?? .null, said: json["said"]?.string,
      ahead: json["ahead"]?.int, startedAt: json["startedAt"]?.string ?? "", endedAt: json["endedAt"]?.string)
  }
}

struct WorkflowQuestion: Hashable, Identifiable {
  var runId: String
  var name: String
  var request = JSON.null
  var kind: String?
  var askedAt = ""
  var threadId: String?
  var environmentId: String?

  var id: String { "\(runId)\n\(name)" }
}

extension WorkflowQuestion {
  init?(_ json: JSON) {
    guard let runId = json["runId"]?.string, let name = json["name"]?.string else { return nil }
    self.init(
      runId: runId, name: name, request: json["request"] ?? .null, kind: json["kind"]?.string, askedAt: json["askedAt"]?.string ?? "",
      threadId: json["thread"]?["threadId"]?.string, environmentId: json["thread"]?["environmentId"]?.string)
  }
}

struct WorkflowSummary: Hashable, Identifiable {
  var name: String
  var version = 0
  var triggers: [String] = []
  /// What its kinds of questions are called.
  var asks: [String: String] = [:]

  var id: String { name }
}

extension WorkflowSummary {
  init?(_ json: JSON) {
    guard let name = json["name"]?.string else { return nil }
    let asks = (json["asks"]?.array ?? []).compactMap { ask in
      ask["kind"]?.string.flatMap { kind in ask["label"]?.string.map { (kind, $0) } }
    }
    self.init(
      name: name, version: json["version"]?.int ?? 0, triggers: (json["triggers"]?.array ?? []).compactMap(\.string),
      asks: Dictionary(asks) { $1 })
  }
}

/// A server's list of workflows and runs, kept current by `workflows.subscribe`.
struct RunsSnapshot: Equatable {
  var workflows: [WorkflowSummary] = []
  /// Newest first.
  var runs: [WorkflowRun] = []
  /// Oldest first.
  var questions: [WorkflowQuestion] = []
  /// Why the workflow files on disk are not the version that runs.
  var problem: String?
  var unlistedRuns = 0
  var unlistedQuestions = 0

  /// Takes a whole list, or the change since the last one (applyWorkflowRunsUpdate).
  mutating func apply(_ update: JSON) {
    if let unlisted = update["unlisted"] {
      (unlistedRuns, unlistedQuestions) = (unlisted["runs"]?.int ?? 0, unlisted["questions"]?.int ?? 0)
    } else {
      (unlistedRuns, unlistedQuestions) = (0, 0)
    }
    let runsSent = (update["runs"]?.array ?? []).compactMap(WorkflowRun.init)
    let questionsSent = (update["questions"]?.array ?? []).compactMap(WorkflowQuestion.init)
    guard let tag = update["_tag"]?.string else {
      workflows = (update["workflows"]?.array ?? []).compactMap(WorkflowSummary.init)
      runs = runsSent
      questions = questionsSent
      problem = update["definition"]?["problem"]?.string
      return
    }
    guard tag == "changed" else { return }
    let removed = Set((update["removed"]?.array ?? []).compactMap(\.string))
    let closed = Set((update["closed"]?.array ?? []).compactMap(WorkflowQuestion.init).map(\.id))
    runs = Self.merged(runs, runsSent, gone: removed).enumerated()
      .sorted { $0.element.startedAt == $1.element.startedAt ? $0.offset < $1.offset : $0.element.startedAt > $1.element.startedAt }
      .map(\.element)
    questions = Self.merged(questions, questionsSent, gone: closed)
      .sorted { ($0.askedAt, $0.runId, $0.name) < ($1.askedAt, $1.runId, $1.name) }
  }

  private static func merged<Entry: Identifiable>(_ held: [Entry], _ changed: [Entry], gone: Set<Entry.ID>) -> [Entry] {
    var fresh = Dictionary(changed.map { ($0.id, $0) }) { $1 }
    let kept = held.compactMap { entry -> Entry? in
      if gone.contains(entry.id) { return nil }
      return fresh.removeValue(forKey: entry.id) ?? entry
    }
    return changed.compactMap { fresh.removeValue(forKey: $0.id) } + kept
  }
}

/// One run with its steps, from `workflows.get`.
struct RunDetail: Equatable {
  var run: WorkflowRun
  var steps: [WorkflowStep] = []
  var references: [RunSubject] = []
  var questions: [WorkflowQuestion] = []
  var children: [WorkflowRun] = []
}

extension RunDetail {
  init?(_ json: JSON) {
    guard let run = json["run"].flatMap(WorkflowRun.init) else { return nil }
    self.init(
      run: run, steps: (json["steps"]?.array ?? []).compactMap(WorkflowStep.init),
      references: (json["references"]?.array ?? []).compactMap { RunSubject($0) },
      questions: (json["questions"]?.array ?? []).compactMap(WorkflowQuestion.init),
      children: (json["children"]?.array ?? []).compactMap(WorkflowRun.init))
  }
}
