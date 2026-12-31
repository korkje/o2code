import Foundation
import T3Kit
import Testing

@testable import Workflows

/// Cases from T3's scheduledTasksSettings.logic.test.ts, scheduledTaskDestination.test.ts,
/// scheduledTaskModel.test.ts, scheduledTaskTimeZone.test.ts and scheduledTaskWorktree.test.ts.

private let pacific = TimeZone(identifier: "America/Los_Angeles")!

private func task(_ change: (inout ScheduledTask) -> Void = { _ in }) -> ScheduledTask {
  var task = ScheduledTask(id: "legacy-task", schedule: .interval(everyMs: 60_000))
  (task.title, task.prompt, task.projectId) = ("Review issues", "Review open issues", "project")
  task.workspace = ["type": "worktree", "baseRef": "release"]
  task.model = ["instanceId": "codex", "model": "gpt-5.4"]
  change(&task)
  return task
}

private func webhookTask(_ webhook: Schedule.Webhook) -> ScheduledTask {
  task {
    $0.schedule = .webhook(webhook)
    ($0.webhookPath, $0.webhookHasSecret) = ("/api/hooks/legacy-task/token", true)
  }
}

private let signature = Schedule.Signature(header: "x-signature", encoding: "base64", prefix: "")
private let signed: JSON = ["header": "x-signature", "encoding": "base64", "prefix": ""]

@Suite struct TaskDraftTests {
  @Test func restoresTheSavedThreadAndCheckoutWhenTheProjectChangesBack() {
    let saved = task {
      ($0.threadId, $0.threadMode) = ("thread:bound", "continue")
      $0.workspace = ["type": "existing_worktree", "worktreePath": "/repos/checkout"]
    }
    var moved = TaskDraft(saved)
    moved.move(to: "project:other", saved: saved)
    #expect(moved.threadId == "")
    var restored = moved
    restored.move(to: saved.projectId, saved: saved)
    #expect(restored.threadId == "thread:bound")
    #expect(restored.existingWorktreePath == "/repos/checkout")
    var fresh = moved
    fresh.threadMode = "new_thread"
    fresh.move(to: saved.projectId, saved: saved)
    #expect(fresh.threadId == "" && fresh.existingWorktreePath == "/repos/checkout")
  }

  @Test func keepsAFixedRunTimeAndRejectsAClearedOne() {
    var draft = TaskDraft(task { $0.schedule = .fixed(timeOfDay: "14:30", weekdays: []) })
    #expect(draft.schedule() == ["type": "fixed_time", "timeOfDay": "14:30"])
    draft.timeOfDay = ""
    #expect(draft.schedule() == nil)
    #expect(TaskDraft(task { $0.schedule = .fixed(timeOfDay: "9:05", weekdays: [1]) }).timeOfDay == "09:05")
  }

  @Test func roundTripsAOneTimeRun() {
    let runAt = "2026-11-03T17:00:42.000Z"
    var draft = TaskDraft(task { $0.schedule = .once(runAt: runAt) }, zone: pacific)
    #expect(draft.kind == .once)
    #expect(draft.schedule(zone: pacific) == ["type": "once", "runAt": .string(runAt)])
    draft.runAt = "2026-11-04T09:30"
    #expect(draft.schedule(zone: pacific) == ["type": "once", "runAt": "2026-11-04T17:30:00.000Z"])
    draft.runAt = ""
    #expect(draft.schedule(zone: pacific) == nil)
  }

  @Test func rejectsATimeSkippedByDaylightSaving() {
    var draft = TaskDraft(task { $0.schedule = .once(runAt: "2027-03-14T18:00:00.000Z") }, zone: pacific)
    draft.runAt = "2027-03-14T02:30"
    #expect(draft.schedule(zone: pacific) == nil)
    #expect(draft.scheduleError(zone: pacific)?.text == "That time does not exist in your time zone.")
  }

  @Test func keepsTheSavedOffsetInAnHourThatRepeats() {
    // 01:30 PST, the second 01:30 on 2026-11-01.
    var draft = TaskDraft(task { $0.schedule = .once(runAt: "2026-11-01T09:30:00.000Z") }, zone: pacific)
    draft.runAt = "2026-11-01T01:35"
    #expect(draft.schedule(zone: pacific) == ["type": "once", "runAt": "2026-11-01T09:35:00.000Z"])
  }

  @Test func keepsAStoredSecretWhenTheFieldIsBlank() {
    var draft = TaskDraft(webhookTask(.init(signature: signature)))
    #expect(draft.kind == .webhook && draft.signatureSecret == "")
    #expect(draft.schedule() == ["type": "webhook", "signature": signed, "maxDeliveryAgeMinutes": .null])
    draft.signatureSecret = " new "
    #expect(draft.schedule()?["signature"]?["secret"] == "new")
  }

  @Test func omitsUntouchedDedupeSettings() {
    var draft = TaskDraft(
      webhookTask(.init(signature: signature, replayKey: "{{headers.delivery-id}}", coalesceKey: "{{body.id}}", coalesceWindowSeconds: 120)))
    draft.title = "Renamed"
    #expect(draft.schedule() == ["type": "webhook", "signature": signed, "maxDeliveryAgeMinutes": .null])
    draft.coalesceWindowSeconds = "240"
    #expect(draft.schedule()?["dedupe"]?["coalesceWindowSeconds"] == 240)
    #expect(draft.schedule()?["dedupe"]?["replayKey"] == "{{headers.delivery-id}}")
    (draft.replayKey, draft.coalesceKey, draft.coalesceWindowSeconds) = ("", "", "")
    #expect(draft.schedule()?["dedupe"] == [:])
  }

  @Test func sendsFiltersOnlyWhenTheFormChangedThem() {
    var draft = TaskDraft(
      webhookTask(
        .init(
          signature: signature,
          filters: [
            .init(path: "headers.x-github-event", op: "equals", value: "pull_request"),
            .init(path: "body.action", op: "in", value: ["opened", "reopened"]),
          ])))
    #expect(draft.filters.map(\.op) == ["equals", "in"])
    draft.title = "Renamed"
    #expect(draft.schedule()?["filters"] == nil)
    var fewer = draft
    fewer.filters.removeLast()
    #expect(fewer.schedule()?["filters"] == [["path": "headers.x-github-event", "op": "equals", "value": "pull_request"]])
    var none = draft
    none.filters = []
    #expect(none.schedule()?["filters"] == [])
    var empty = draft
    empty.filters = [FilterDraft(path: "body.action", op: "in", value: " , ")]
    #expect(empty.schedule() == nil)
  }

  @Test func keepsUntouchedLegacyFilterPathsButRejectsSubmittingThem() {
    var draft = TaskDraft(webhookTask(.init(signature: signature, filters: [.init(path: "body.action.", op: "exists")])))
    draft.title = "Renamed"
    #expect(draft.schedule() != nil && draft.schedule()?["filters"] == nil)
    #expect(draft.schedule(sendWebhookSettings: true) == nil)
    var more = draft
    more.filters.append(FilterDraft(path: "body.repo", op: "exists"))
    #expect(more.schedule() == nil)
    draft.filters = []
    #expect(draft.schedule()?["filters"] == [])
  }

  @Test func checksWebhookKeysAndLimits() {
    var draft = TaskDraft()
    draft.kind = .webhook
    draft.maxDeliveryAgeMinutes = "0"
    #expect(draft.scheduleError()?.title == "Invalid age limit")
    draft.maxDeliveryAgeMinutes = "1440"
    draft.replayKey = "{{body.}}"
    #expect(draft.scheduleError()?.text == "Duplicate request key must contain a valid request placeholder.")
    draft.replayKey = "{{request}}"
    draft.coalesceWindowSeconds = "9"
    #expect(draft.scheduleError()?.text == "Coalesce window must be whole seconds from 10 to 3600.")
    #expect(TaskDraft.isDedupeTemplate("pr-{{ body.number }}"))
    #expect(!TaskDraft.isDedupeTemplate("{{body.id}} }}"))
    #expect(!TaskDraft.isDedupeTemplate("plain"))
  }

  private func complete() -> TaskDraft {
    var draft = TaskDraft()
    (draft.title, draft.prompt, draft.projectId) = (" Watch ", "Do it", "project")
    draft.model = ModelChoice(agentId: "codex", model: "gpt-5.4")
    return draft
  }

  private func input(_ draft: TaskDraft, saved: ScheduledTask? = nil, abilities: ScheduleAbilities = .init(once: true)) -> Result<JSON, DraftError> {
    draft.input(saved: saved, openedWebhook: saved?.schedule.isWebhook ?? false, abilities: abilities, baseRefs: [("trunk", true)])
  }

  @Test func savesWhatT3Saves() throws {
    let sent = try input(complete(), abilities: .init(once: true, threadModes: true, sendMode: true, gateScripts: true)).get()
    #expect(sent["title"] == "Watch")
    #expect(sent["threadId"] == JSON.null && sent["unbindThread"] == nil && sent["id"] == nil)
    #expect(sent["threadMode"] == "new_thread" && sent["sendMode"] == nil && sent["gateScript"] == JSON.null)
    #expect(sent["workspaceStrategy"] == ["type": "worktree", "baseRef": "trunk", "startFromOrigin": true])
    #expect(sent["schedule"] == ["type": "fixed_time", "timeOfDay": "09:00", "weekdays": [1, 2, 3, 4, 5]])
    #expect(sent["creationSource"] == "web")
  }

  @Test func leavesOutWhatAnOlderServerDoesNotKnow() throws {
    let sent = try input(complete(), abilities: .init()).get()
    #expect(sent["threadMode"] == nil && sent["gateScript"] == nil)
    var once = complete()
    (once.kind, once.runAt) = (.once, "2027-01-02T10:00")
    guard case .failure(let error) = input(once, abilities: .init()) else { return #expect(Bool(false), "should not save") }
    #expect(error.title == "Once is not available here")
  }

  @Test func unbindsAClearedThreadAndSaysSo() throws {
    let saved = task { ($0.id, $0.threadId, $0.threadMode) = ("t1", "thread:1", "continue") }
    var draft = TaskDraft(saved)
    draft.threadId = ""
    let sent = try input(draft, saved: saved).get()
    #expect(sent["unbindThread"] == true && sent["id"] == "t1" && sent["requireExisting"] == true)
  }

  @Test func refusesAnUnfinishedForm() {
    var draft = complete()
    draft.prompt = " "
    guard case .failure(let error) = input(draft) else { return #expect(Bool(false)) }
    #expect(error.title == "Scheduled task is incomplete")
    draft = complete()
    (draft.kind, draft.intervalMinutes) = (.interval, "0.5")
    guard case .failure(let short) = input(draft) else { return #expect(Bool(false)) }
    #expect(short.title == "Invalid interval")
    draft = complete()
    (draft.kind, draft.signatureEnabled) = (.webhook, true)
    guard case .failure(let secret) = input(draft) else { return #expect(Bool(false)) }
    #expect(secret.title == "Signing secret is required")
    draft = complete()
    draft.workspaceMode = "existing_worktree"
    guard case .failure(let path) = input(draft) else { return #expect(Bool(false)) }
    #expect(path.title == "Checkout path is required")
  }

  @Test func sendsWebhookSettingsWholeWhenTheyCannotBeKept() throws {
    let opened = webhookTask(.init(filters: [.init(path: "body.a", op: "exists")]))
    let changed = task { $0.schedule = .interval(everyMs: 60_000) }
    var draft = TaskDraft(opened)
    draft.model = ModelChoice(agentId: "codex", model: "gpt-5.4")
    let sent = try draft.input(saved: changed, openedWebhook: true, abilities: .init(), baseRefs: []).get()
    #expect(sent["schedule"]?["filters"] == [["path": "body.a", "op": "exists"]])
    #expect(sent["schedule"]?["dedupe"] == [:])
  }

  @Test func keepsAPickedBaseAndElseUsesTheDefaultBranch() {
    #expect(TaskDraft.baseRef(" release ", refs: [("master", true)]) == "release")
    #expect(TaskDraft.baseRef("feat\u{a0}", refs: [("main", true)]) == "feat\u{a0}")
    #expect(TaskDraft.baseRef("", refs: [("feature", false), ("master", true)]) == "master")
    #expect(TaskDraft.baseRef(" ", refs: [("origin/develop", true)]) == "origin/develop")
    #expect(TaskDraft.baseRef("", refs: [("origin/master", false)]) == "origin/master")
    #expect(TaskDraft.baseRef("", refs: []) == "main")
  }
}

@Suite struct DefaultModelTests {
  private let agents = Agent.list([
    [
      "instanceId": "claude", "driver": "claudeAgent", "enabled": true, "installed": true, "status": "error",
      "models": [["slug": "opus"]],
    ],
    [
      "instanceId": "codex", "driver": "codex", "enabled": true, "installed": true, "status": "ready",
      "models": [["slug": "hidden", "isDefault": true], ["slug": "listed"], ["slug": "chosen"]],
    ],
  ])

  private func pick(project: String? = nil, configured: (String, String)? = nil, hidden: [String] = []) -> ModelChoice? {
    TaskDraft.defaultModel(
      agents: agents, project: project.map { ModelChoice(agentId: "codex", model: $0) },
      configured: configured.map { ModelChoice(agentId: $0.0, model: $0.1) }, hidden: ["codex": Set(hidden)])
  }

  @Test func prefersTheProjectsThenTheServersThenTheListed() {
    #expect(pick(project: "chosen", configured: ("codex", "listed"))?.model == "chosen")
    #expect(pick(configured: ("codex", "listed"))?.model == "listed")
    #expect(pick()?.model == "hidden")
  }

  @Test func skipsWhatCannotRunOrIsHidden() {
    #expect(pick(configured: ("claude", "opus"), hidden: ["hidden"])?.model == "listed")
    #expect(pick(configured: ("codex", "hidden"), hidden: ["hidden"])?.agentId == "codex")
  }
}

@Suite struct DestinationTests {
  private func shell() -> [ThreadSummary] {
    var sequence = 0.0
    func row(_ id: String, _ title: String, _ updated: String, project: String = "project-a", archived: Bool = false) -> JSON {
      sequence += 1
      return [
        "kind": "thread.updated", "sequence": .number(sequence),
        "thread": [
          "id": .string(id), "projectId": .string(project), "title": .string(title), "latestUserMessageAt": .string(updated),
          "createdAt": .string(updated), "updatedAt": .string(updated), "archivedAt": archived ? .string(updated) : .null,
        ],
      ]
    }
    var shell = Shell(serverId: "s")
    for event in [
      row("thread-older", "Café notes", "2026-12-09T00:00:00.000Z"), row("thread-bound", "Release notes draft", "2026-12-01T00:00:00.000Z"),
      row("thread-newer", "   ", "2026-12-10T12:00:00.000Z"), row("thread-other-project", "Else", "2026-12-10T00:00:00.000Z", project: "project-b"),
      row("workflow:abc", "A step", "2026-12-11T00:00:00.000Z"),
    ] { shell.apply(event) }
    return Array(shell.threads.values)
  }

  @Test func listsTheBoundThreadFirstThenTheNewest() {
    let rows = TaskDraft.destinations(shell(), project: "project-a", current: "thread-bound", query: "")
    #expect(rows.map(\.id) == ["thread-bound", "thread-newer", "thread-older"])
    #expect(rows.map(\.title) == ["Release notes draft", "Untitled thread", "Café notes"])
    #expect(TaskDraft.destinations(shell(), project: "project-a", current: "thread-bound", query: "cafe").map(\.id) == ["thread-older"])
  }
}

@Suite struct ScheduleWordTests {
  @Test func labelsSchedulesAsT3Does() {
    let locale = Locale(identifier: "en_GB")
    func label(_ schedule: Schedule, zone: String? = nil) -> String { ScheduleWords.label(schedule, timeZone: zone, locale: locale) }
    #expect(label(.interval(everyMs: 900_000)) == "Every 15 min")
    #expect(label(.interval(everyMs: 90_000)) == "Every 90 sec")
    #expect(label(.fixed(timeOfDay: "09:00", weekdays: [1, 2, 3, 4, 5]), zone: "Etc/UTC") == "Weekdays at 9:00 UTC")
    #expect(label(.fixed(timeOfDay: "09:00", weekdays: [])) == "Daily at 9:00")
    #expect(label(.fixed(timeOfDay: "09:00", weekdays: [3, 1])) == "Mon, Wed at 9:00")
    #expect(label(.webhook(.init())) == "On webhook")
    #expect(label(.other("lunar")) == "Schedule from a newer T3 Code")
  }

  @Test func labelsEachRunWithItsSeasonalOffset() {
    #expect(ScheduleWords.zoneLabel("America/Los_Angeles", at: "2026-01-15T17:00:00Z") == "PST")
    #expect(ScheduleWords.zoneLabel("America/Los_Angeles", at: "2026-07-15T17:00:00Z") == "PDT")
    #expect(ScheduleWords.zoneLabel("America/Los_Angeles") == "PT")
    #expect(ScheduleWords.zoneLabel("GMT") == "UTC")
    #expect(ScheduleWords.zoneLabel("Nowhere/Town") == nil)
  }

  @Test func saysWhenTheNextRunIs() {
    let now = JSON.parseDate("2026-12-31T12:00:00Z")!
    func next(_ seconds: Double) -> String { ScheduleWords.next(JSON.date(now.addingTimeInterval(seconds)).string, now: now) }
    #expect(ScheduleWords.next(nil, now: now) == "Not scheduled")
    #expect(next(30) == "in under a minute")
    #expect(next(61) == "in 2m")
    #expect(next(3 * 3600) == "in 3h")
    #expect(next(3 * 86_400) == "in 3d")
    #expect(next(-120) == "2m ago")
  }

  @Test func reportsAPostedRunThatIsNotFinished() {
    #expect(task { ($0.lastRunStatus, $0.lastRunQueued) = ("succeeded", true) }.status == "queued")
    #expect(task { ($0.lastRunStatus, $0.lastRunInProgress) = ("succeeded", true) }.status == "running")
    #expect(task { ($0.lastRunStatus, $0.lastRunQueued) = ("failed", true) }.status == "failed")
    #expect(ScheduleWords.status("never") == nil)
    #expect(ScheduleWords.delivery("accepted", pendingWindow: true) == "Opened window")
    #expect(ScheduleWords.delivery("something_new") == "something new")
  }

  @Test func suggestsTheNextWholeHour() {
    let kolkata = TimeZone(identifier: "Asia/Kolkata")!
    let lordHowe = TimeZone(identifier: "Australia/Lord_Howe")!
    #expect(LocalTime.nextHour(after: JSON.parseDate("2026-03-10T04:40:00Z")!, in: kolkata) == JSON.parseDate("2026-03-10T05:30:00Z"))
    // 01:10 local before 02:00 jumps to 02:30; suggest 03:00, not 02:30.
    #expect(LocalTime.nextHour(after: JSON.parseDate("2026-10-03T14:40:00Z")!, in: lordHowe) == JSON.parseDate("2026-10-03T16:00:00Z"))
  }

  @Test func saysWhereAWebhookCanBeCalledFrom() {
    let local = WebhookAddress(path: "/api/hooks/a/b", url: nil, server: URL(string: "http://127.0.0.1:4812")!)
    #expect(local.address == "http://127.0.0.1:4812/api/hooks/a/b")
    #expect(local.note?.hasPrefix("Only this computer") == true)
    #expect(WebhookAddress(path: "/x", url: nil, server: URL(string: "https://box.example")!).note?.hasPrefix("Works wherever") == true)
    #expect(WebhookAddress(path: "/x", url: "https://t3.example/x", server: URL(string: "http://127.0.0.1")!).note == nil)
  }

  @Test func quotesTheStartCommand() {
    #expect(StartModel.quoted("release") == "release")
    #expect(StartModel.quoted(#"{"note":"it's"}"#) == #"'{"note":"it'\''s"}'"#)
  }

  @Test func tellsAnOldServerFromOneWithWorkflowsOff() {
    #expect(WorkflowsSetting(known: false, settings: [:]) == .unknown)
    #expect(WorkflowsSetting(known: true, settings: [:]) == .missing)
    #expect(WorkflowsSetting(known: true, settings: ["workflowsEnabled": false]) == .off)
    #expect(WorkflowsSetting(known: true, settings: ["workflowsEnabled": true]) == .on)
  }
}
