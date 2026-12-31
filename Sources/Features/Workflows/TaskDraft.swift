import Foundation
import T3Kit

// The task form and the rules it is saved by (apps/web/src/components/settings/scheduledTasksSettings.logic.ts).

/// What the server can do with a task. An older one leaves abilities out.
struct ScheduleAbilities: Equatable {
  var once = false
  var threadModes = false
  var sendMode = false
  var gateScripts = false

  init(once: Bool = false, threadModes: Bool = false, sendMode: Bool = false, gateScripts: Bool = false) {
    (self.once, self.threadModes, self.sendMode, self.gateScripts) = (once, threadModes, sendMode, gateScripts)
  }

  init(_ capabilities: JSON?) {
    once = capabilities?["oneTimeSchedules"]?.bool == true
    threadModes = capabilities?["scheduledTaskThreadModes"]?.bool == true
    sendMode = capabilities?["scheduledTaskSendMode"]?.bool == true
    gateScripts = capabilities?["scheduledTaskGateScripts"]?.bool == true
  }
}

enum ScheduleKind: String, CaseIterable {
  case fixed, once, interval, webhook

  var title: String {
    switch self {
    case .fixed: "At a time"
    case .once: "Once"
    case .interval: "Every interval"
    case .webhook: "On webhook"
    }
  }
}

struct FilterDraft: Identifiable, Equatable {
  var id = UUID().uuidString
  var path = ""
  var op = "equals"
  var value = ""

  static let ops = [("equals", "equals"), ("notEquals", "does not equal"), ("in", "is one of"), ("startsWith", "starts with"), ("exists", "exists")]

  init(path: String = "", op: String = "equals", value: String = "") { (self.path, self.op, self.value) = (path, op, value) }

  init(_ filter: Schedule.Filter) {
    path = filter.path
    op = filter.op
    value = filter.op == "exists" ? "" : filter.value.array.map { $0.compactMap(\.string).joined(separator: ", ") } ?? filter.value.string ?? ""
  }

  private static func isPath(_ text: String) -> Bool { text.wholeMatch(of: /(body|headers|query)(\.\s*[^.\s][^.]*)*/) != nil }

  /// The rows as the server takes them, or what is wrong with the first it would not take.
  static func parse(_ rows: [FilterDraft]) -> Result<JSON, DraftError> {
    guard rows.count <= 16 else { return .failure(DraftError(title: "Invalid filter", text: "Use at most 16 filters.")) }
    var filters: [JSON] = []
    for (index, row) in rows.enumerated() {
      let path = row.path.trimmingCharacters(in: .whitespacesAndNewlines)
      let values = row.value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
      let needs = "Filter \(index + 1) needs a path under body, headers or query"
      guard isPath(path), row.op != "in" || !values.isEmpty else {
        let rest = row.op == "exists" ? "." : row.op == "in" ? ", and at least one value." : ", and a value."
        return .failure(DraftError(title: "Invalid filter", text: needs + rest))
      }
      var filter: [String: JSON] = ["path": .string(path), "op": .string(row.op)]
      if row.op == "in" { filter["value"] = .array(values.map { .string($0) }) }
      if row.op != "in", row.op != "exists" { filter["value"] = .string(row.value) }
      filters.append(.object(filter))
    }
    return .success(.array(filters))
  }

  static func changed(_ saved: [FilterDraft], _ current: [FilterDraft]) -> Bool {
    saved.count != current.count
      || zip(saved, current).contains { old, new in old.path != new.path || old.op != new.op || (old.op != "exists" && old.value != new.value) }
  }
}

struct DraftError: Error, Equatable {
  var title: String
  var text: String
}

struct TaskDraft: Equatable {
  var editingId: String?
  var title = ""
  var prompt = ""
  var enabled = true
  var kind = ScheduleKind.fixed
  var intervalMinutes = "15"
  var timeOfDay = "09:00"
  /// Local date and time on this Mac, such as 2026-11-02T15:00.
  var runAt = ""
  /// The stored run time, sent back unchanged when the field was not edited.
  var savedRunAt = ""
  var weekdays: Set<Int> = [1, 2, 3, 4, 5]
  var projectId = ""
  var threadId = ""
  /// The thread the form opened with, so a save can tell a cleared destination from an unbound one.
  var savedThreadId = ""
  var threadMode = "new_thread"
  var sendMode = "queue"
  var workspaceMode = "worktree"
  /// Empty picks the project's default branch.
  var baseRef = ""
  var startFromOrigin = true
  var existingWorktreePath = ""
  var model: ModelChoice?
  var runtimeMode = "full-access"
  var interactionMode = "default"
  var gateScript = ""
  var signatureEnabled = false
  var signatureHeader = "x-hub-signature-256"
  var signatureEncoding = "hex"
  var signaturePrefix = "sha256="
  /// Write only: empty keeps the secret already stored on the server.
  var signatureSecret = ""
  var maxDeliveryAgeMinutes = ""
  var filters: [FilterDraft] = []
  var savedFilters: [FilterDraft] = []
  var replayKey = ""
  var coalesceKey = ""
  var coalesceWindowSeconds = ""
  var savedDedupe = ["", "", ""]

  static let webhookPrompt = "Handle this webhook:\n{{body}}"
}

extension TaskDraft {
  init(_ task: ScheduledTask, zone: TimeZone = .current) {
    self.init()
    editingId = task.id
    title = task.title
    prompt = task.prompt
    enabled = task.enabled
    weekdays = Set(0...6)
    switch task.schedule {
    case .interval(let everyMs):
      kind = .interval
      let minutes = max(1, everyMs / 60_000)
      intervalMinutes = minutes == minutes.rounded() ? String(Int(minutes)) : String(minutes)
    case .fixed(let time, let days):
      kind = .fixed
      // A time field shows nothing for an unpadded hour such as 9:05, which agents may save.
      timeOfDay = time.count < 5 ? String(repeating: "0", count: 5 - time.count) + time : time
      if !days.isEmpty { weekdays = Set(days) }
    case .once(let at):
      kind = .once
      runAt = JSON.parseDate(at).map { LocalTime.text($0, in: zone) } ?? ""
      savedRunAt = at
    case .webhook(let webhook):
      kind = .webhook
      if let signature = webhook.signature {
        (signatureEnabled, signatureHeader, signatureEncoding, signaturePrefix) = (true, signature.header, signature.encoding, signature.prefix)
      }
      maxDeliveryAgeMinutes = webhook.maxDeliveryAgeMinutes.map(String.init) ?? ""
      filters = webhook.filters.map(FilterDraft.init)
      savedFilters = filters
      (replayKey, coalesceKey, coalesceWindowSeconds) = (webhook.replayKey, webhook.coalesceKey, webhook.coalesceWindowSeconds.map(String.init) ?? "")
      savedDedupe = [replayKey, coalesceKey, coalesceWindowSeconds]
    case .other: break
    }
    projectId = task.projectId
    threadId = task.threadId ?? ""
    savedThreadId = threadId
    threadMode = task.mode
    sendMode = task.sendMode
    take(workspace: task.workspace)
    if let agent = task.model["instanceId"]?.string, let name = task.model["model"]?.string {
      let options = (task.model["options"]?.array ?? []).compactMap { item in item["id"]?.string.map { ($0, item["value"] ?? .null) } }
      model = ModelChoice(agentId: agent, model: name, options: Dictionary(options) { $1 })
    }
    runtimeMode = task.runtimeMode
    interactionMode = task.interactionMode
    gateScript = task.gateScript ?? ""
  }

  private mutating func take(workspace: JSON) {
    workspaceMode = workspace["type"]?.string ?? "root"
    baseRef = workspaceMode == "worktree" ? workspace["baseRef"]?.string ?? "" : ""
    startFromOrigin = workspaceMode == "worktree" ? workspace["startFromOrigin"]?.bool ?? false : true
    existingWorktreePath = workspaceMode == "existing_worktree" ? workspace["worktreePath"]?.string ?? "" : ""
  }

  /// Leaves the thread but keeps the mode. New threads stay out of the shared checkout.
  mutating func unbindThread() {
    guard !threadId.isEmpty else { return }
    threadId = ""
    if workspaceMode == "root" { (workspaceMode, startFromOrigin) = ("worktree", true) }
  }

  /// Back in the task's own project, its saved thread and workspace return.
  mutating func move(to project: String, saved: ScheduledTask?) {
    guard project != projectId else { return }
    projectId = project
    if let saved, project == saved.projectId {
      take(workspace: saved.workspace)
      threadId = saved.threadId ?? ""
      if threadMode == "new_thread" { unbindThread() }
    } else {
      unbindThread()
      (baseRef, existingWorktreePath) = ("", "")
    }
  }

  /// Nil for a limit that is not whole minutes from 1 to 1440; `.some(nil)` for no limit.
  static func maxDeliveryAge(_ text: String) -> Int?? {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    if trimmed.isEmpty { return .some(nil) }
    guard let minutes = Double(trimmed), minutes == minutes.rounded(), minutes > 0, minutes <= 1440 else { return nil }
    return .some(Int(minutes))
  }

  /// At least one `{{body…}}`, `{{headers…}}`, `{{query…}}` or `{{request}}`, and no stray braces.
  static func isDedupeTemplate(_ text: String) -> Bool {
    let placeholder = /\{\{([^{}]*)\}\}/
    let found = text.matches(of: placeholder)
    let rest = text.replacing(placeholder, with: "")
    return !found.isEmpty
      && found.allSatisfy { $0.output.1.trimmingCharacters(in: .whitespaces).wholeMatch(of: /(?:body|headers|query)(?:\.\s*[^.\s][^.]*)*|request/) != nil }
      && !rest.contains("{{") && !rest.contains("}}")
  }

  /// What is wrong with the schedule, if anything.
  func scheduleError(zone: TimeZone = .current) -> DraftError? {
    func badTime(_ text: String) -> DraftError { DraftError(title: "Invalid run time", text: text) }
    switch kind {
    case .once:
      guard let date = LocalTime.date(runAt, in: zone) else { return badTime("Pick a date and time.") }
      // A time skipped by a daylight saving change comes back as a different clock time.
      return LocalTime.text(date, in: zone) == runAt ? nil : badTime("That time does not exist in your time zone.")
    case .fixed: return timeOfDay.isEmpty ? badTime("Pick a time.") : nil
    case .interval: return nil
    case .webhook:
      if Self.maxDeliveryAge(maxDeliveryAgeMinutes) == nil {
        return DraftError(title: "Invalid age limit", text: "Enter whole minutes from 1 to 1440, or leave it blank.")
      }
      func bad(_ text: String) -> DraftError { DraftError(title: "Invalid webhook settings", text: text) }
      for (key, name) in [(replayKey, "Duplicate request key"), (coalesceKey, "Coalesce key")] {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty, !Self.isDedupeTemplate(key) { return bad("\(name) must contain a valid request placeholder.") }
      }
      let window = coalesceWindowSeconds.trimmingCharacters(in: .whitespaces)
      if !window.isEmpty, Int(window).map({ !(10...3600).contains($0) }) ?? true {
        return bad("Coalesce window must be whole seconds from 10 to 3600.")
      }
      return nil
    }
  }

  /// The schedule as T3 takes it, or nil while something is wrong with it. A webhook's filters and
  /// keys are left out when untouched, so saving another field keeps what the server has.
  func schedule(sendWebhookSettings: Bool = false, zone: TimeZone = .current) -> JSON? {
    guard scheduleError(zone: zone) == nil else { return nil }
    switch kind {
    case .once: return ["type": "once", "runAt": .string(runInstant(zone: zone))]
    case .interval:
      return ["type": "interval", "everyMs": .number(((Double(intervalMinutes) ?? 0) * 60_000).rounded())]
    case .fixed:
      var fields: [String: JSON] = ["type": "fixed_time", "timeOfDay": .string(timeOfDay)]
      if !weekdays.isEmpty, weekdays.count < 7 { fields["weekdays"] = .array(weekdays.sorted().map { .number(Double($0)) }) }
      return .object(fields)
    case .webhook:
      var fields: [String: JSON] = ["type": "webhook"]
      let secret = signatureSecret.trimmingCharacters(in: .whitespacesAndNewlines)
      var signature: [String: JSON] = [
        "header": .string(signatureHeader.trimmingCharacters(in: .whitespaces)), "encoding": .string(signatureEncoding),
        "prefix": .string(signaturePrefix),
      ]
      if !secret.isEmpty { signature["secret"] = .string(secret) }
      fields["signature"] = signatureEnabled ? .object(signature) : .null
      fields["maxDeliveryAgeMinutes"] = Self.maxDeliveryAge(maxDeliveryAgeMinutes).flatMap { $0 }.map { .number(Double($0)) } ?? .null
      if sendWebhookSettings || [replayKey, coalesceKey, coalesceWindowSeconds] != savedDedupe {
        var dedupe: [String: JSON] = [:]
        let replay = replayKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let coalesce = coalesceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !replay.isEmpty { dedupe["replayKey"] = .string(replay) }
        if !coalesce.isEmpty { dedupe["coalesceKey"] = .string(coalesce) }
        if let window = Int(coalesceWindowSeconds.trimmingCharacters(in: .whitespaces)) { dedupe["coalesceWindowSeconds"] = .number(Double(window)) }
        fields["dedupe"] = .object(dedupe)
      }
      if sendWebhookSettings || FilterDraft.changed(savedFilters, filters) {
        guard case .success(let parsed) = FilterDraft.parse(filters) else { return nil }
        fields["filters"] = parsed
      }
      return .object(fields)
    }
  }

  private func runInstant(zone: TimeZone) -> String {
    let saved = JSON.parseDate(savedRunAt)
    if let saved, LocalTime.text(saved, in: zone) == runAt { return savedRunAt }
    // A local time has no offset. In an hour that repeats when clocks go back, keep the saved one's.
    if let saved, let utc = LocalTime.date(runAt, in: .gmt) {
      let kept = utc.addingTimeInterval(-Double(zone.secondsFromGMT(for: saved)))
      if LocalTime.text(kept, in: zone) == runAt { return JSON.date(kept).string ?? "" }
    }
    return LocalTime.date(runAt, in: zone).flatMap { JSON.date($0).string } ?? ""
  }

  /// The whole save, or what stops it. `saved` is the task as the server has it now.
  func input(
    saved: ScheduledTask?, openedWebhook: Bool, abilities: ScheduleAbilities, baseRefs: [(name: String, isDefault: Bool)],
    zone: TimeZone = .current
  ) -> Result<JSON, DraftError> {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, !prompt.isEmpty, !projectId.isEmpty, let model else {
      return .failure(DraftError(title: "Scheduled task is incomplete", text: "Add a title, prompt, project, and model."))
    }
    // A save leaves untouched webhook settings for the server to keep, which it can only do while
    // the task is still the webhook the form opened on.
    let sendAll = saved.map { !(openedWebhook && $0.schedule.isWebhook) } ?? false
    if let error = scheduleError(zone: zone) { return .failure(error) }
    if kind == .once, !abilities.once, !(saved.map { if case .once = $0.schedule { true } else { false } } ?? false) {
      return .failure(
        DraftError(
          title: "Once is not available here",
          text: "This server runs an older T3 Code. Update it to schedule a one-time task, or pick another schedule."))
    }
    if kind == .interval, (Double(intervalMinutes) ?? 0) < 1 {
      return .failure(DraftError(title: "Invalid interval", text: "Enter an interval of at least one minute."))
    }
    if kind == .webhook, signatureEnabled {
      let needsSecret = !(saved?.webhookHasSecret ?? false) && signatureSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      if signatureHeader.trimmingCharacters(in: .whitespaces).isEmpty || needsSecret {
        return .failure(DraftError(title: "Signing secret is required", text: "Enter the signature header and secret."))
      }
    }
    if kind == .webhook, case .failure(let error) = FilterDraft.parse(filters),
      sendAll || FilterDraft.changed(savedFilters, filters)
    {
      return .failure(error)
    }
    guard let schedule = schedule(sendWebhookSettings: sendAll, zone: zone) else {
      return .failure(DraftError(title: "Invalid schedule", text: "Check the schedule."))
    }
    let bound = threadMode != "new_thread" && !threadId.isEmpty
    var workspace: [String: JSON] = ["type": .string(workspaceMode)]
    if workspaceMode == "worktree" {
      workspace["baseRef"] = .string(Self.baseRef(baseRef, refs: baseRefs))
      workspace["startFromOrigin"] = .bool(startFromOrigin)
    } else if workspaceMode == "existing_worktree" {
      let path = existingWorktreePath.trimmingCharacters(in: .whitespacesAndNewlines)
      if path.isEmpty {
        return .failure(DraftError(title: "Checkout path is required", text: "Enter the path of the checkout to run in."))
      }
      workspace["worktreePath"] = .string(path)
    }
    var selection: [String: JSON] = ["instanceId": .string(model.agentId), "model": .string(model.model)]
    if !model.options.isEmpty {
      selection["options"] = .array(model.options.sorted { $0.key < $1.key }.map { ["id": .string($0.key), "value": $0.value] })
    }
    var input: [String: JSON] = [
      "title": .string(title), "prompt": .string(prompt), "enabled": .bool(enabled), "schedule": schedule, "projectId": .string(projectId),
      "threadId": bound ? .string(threadId) : .null, "workspaceStrategy": .object(workspace), "modelSelection": .object(selection),
      "runtimeMode": .string(runtimeMode), "interactionMode": .string(interactionMode), "creationSource": "web",
    ]
    if let editingId { (input["id"], input["requireExisting"]) = (.string(editingId), true) }
    if !bound, !savedThreadId.isEmpty { input["unbindThread"] = true }
    if abilities.threadModes { input["threadMode"] = .string(threadMode) }
    if sendMode != (saved?.sendMode ?? "queue") { input["sendMode"] = .string(sendMode) }
    if abilities.gateScripts {
      let script = gateScript.trimmingCharacters(in: .whitespacesAndNewlines)
      input["gateScript"] = script.isEmpty || kind == .webhook ? .null : .string(script)
    }
    return .success(.object(input))
  }

  /// An empty base is the project's default branch, else `main` or `master`.
  static func baseRef(_ picked: String, refs: [(name: String, isDefault: Bool)]) -> String {
    // Only the plain spaces Git forbids, so a name with another kind of space stays as it is.
    let trimmed = picked.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\u{0B}\u{0C}"))
    if !trimmed.isEmpty { return trimmed }
    if let found = refs.first(where: \.isDefault) { return found.name }
    for name in ["main", "master"] {
      if let found = refs.first(where: { $0.name == name || $0.name == "origin/\(name)" }) { return found.name }
    }
    return "main"
  }

  /// The model a new task starts on: the project's, then the server's default, then the first the
  /// picker lists, its default first. Hidden models and agents that cannot run are passed over.
  static func defaultModel(agents: [Agent], project: ModelChoice?, configured: ModelChoice?, hidden: [String: Set<String>]) -> ModelChoice? {
    var hiddenDefault: String?
    for choice in [project, configured].compactMap(\.self) {
      guard agents.contains(where: { $0.id == choice.agentId && $0.isReady }) else { continue }
      if hidden[choice.agentId]?.contains(choice.model) == true {
        hiddenDefault = hiddenDefault ?? choice.agentId
        continue
      }
      return choice
    }
    let listed = agents.filter(\.isReady).flatMap { agent in
      agent.models.filter { hidden[agent.id]?.contains($0.id) != true }.map { (agent: agent.id, model: $0) }
    }
    let same = listed.filter { $0.agent == hiddenDefault }
    let candidates = same.isEmpty ? listed : same
    let found = candidates.first { $0.model.isDefault } ?? candidates.first
    return found.map { ModelChoice(agentId: $0.agent, model: $0.model.id) }
  }

  /// Threads a task can post to: the one it has first, then the project's, newest first.
  static func destinations(
    _ threads: [ThreadSummary], project: String, current: String, query: String
  ) -> [(id: String, title: String)] {
    func matches(_ title: String) -> Bool { query.isEmpty || title.localizedStandardContains(query) }
    func title(_ thread: ThreadSummary) -> String {
      let trimmed = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? "Untitled thread" : trimmed
    }
    // Threads of workflow steps are the workflow's own, and T3 lists none of them.
    var rows = threads.filter {
      $0.projectId == project && $0.id != current && !$0.isArchived && !$0.isChild && !$0.id.hasPrefix("workflow:") && matches($0.title)
    }
      .sorted { $0.lastMessageAt > $1.lastMessageAt }.map { (id: $0.id, title: title($0)) }
    if !current.isEmpty {
      let found = threads.first { $0.id == current }
      if matches(found?.title ?? "") { rows.insert((current, found.map(title) ?? "A thread that is no longer listed"), at: 0) }
    }
    return rows
  }
}

/// A date and time without a zone, as the form edits it.
enum LocalTime {
  private static func calendar(_ zone: TimeZone) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
  }

  static func text(_ date: Date, in zone: TimeZone = .current) -> String {
    let parts = calendar(zone).dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return String(format: "%04d-%02d-%02dT%02d:%02d", parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!)
  }

  static func date(_ text: String, in zone: TimeZone = .current) -> Date? {
    guard let match = text.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/) else { return nil }
    let parts = DateComponents(
      year: Int(match.output.1), month: Int(match.output.2), day: Int(match.output.3), hour: Int(match.output.4), minute: Int(match.output.5))
    return calendar(zone).date(from: parts)
  }

  /// The next whole hour, which a one-time task starts out at.
  static func nextHour(after now: Date, in zone: TimeZone = .current) -> Date {
    let calendar = calendar(zone)
    var next = calendar.nextDate(after: now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(3600)
    // Half-hour daylight saving jumps can land between hours.
    if calendar.component(.minute, from: next) != 0 {
      next = calendar.nextDate(after: next, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? next
    }
    return next
  }
}
