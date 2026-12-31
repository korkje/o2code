import Foundation
import T3Kit

// Scheduled tasks as T3 stores and words them (packages/contracts/src/scheduledTask.ts).

enum Schedule: Equatable {
  case interval(everyMs: Double)
  /// A time of day in the server's time zone, "HH:MM". Days are 0 for Sunday to 6; none means every day.
  case fixed(timeOfDay: String, weekdays: [Int])
  case once(runAt: String)
  case webhook(Webhook)
  /// From a newer server.
  case other(String)

  struct Webhook: Equatable {
    var signature: Signature?
    var maxDeliveryAgeMinutes: Int?
    var replayKey = ""
    var coalesceKey = ""
    var coalesceWindowSeconds: Int?
    var filters: [Filter] = []
  }

  struct Signature: Equatable {
    var header: String
    var encoding = "hex"
    var prefix = ""
  }

  struct Filter: Equatable {
    var path: String
    var op: String
    /// Text, a list for `in`, nothing for `exists`.
    var value = JSON.null
  }

  init(_ json: JSON) {
    switch json["type"]?.string {
    case "interval": self = .interval(everyMs: json["everyMs"]?.number ?? 0)
    case "fixed_time":
      self = .fixed(timeOfDay: json["timeOfDay"]?.string ?? "", weekdays: (json["weekdays"]?.array ?? []).compactMap(\.int))
    case "once": self = .once(runAt: json["runAt"]?.string ?? "")
    case "webhook":
      self = .webhook(
        Webhook(
          signature: json["signature"].flatMap { signature in
            signature["header"]?.string.map {
              Signature(header: $0, encoding: signature["encoding"]?.string ?? "hex", prefix: signature["prefix"]?.string ?? "")
            }
          },
          maxDeliveryAgeMinutes: json["maxDeliveryAgeMinutes"]?.int,
          replayKey: json["dedupe"]?["replayKey"]?.string ?? "",
          coalesceKey: json["dedupe"]?["coalesceKey"]?.string ?? "",
          coalesceWindowSeconds: json["dedupe"]?["coalesceWindowSeconds"]?.int,
          filters: (json["filters"]?.array ?? []).map {
            Filter(path: $0["path"]?.string ?? "", op: $0["op"]?.string ?? "", value: $0["value"] ?? .null)
          }))
    case let type: self = .other(type ?? "")
    }
  }

  var isWebhook: Bool { if case .webhook = self { true } else { false } }
  var isKnown: Bool { if case .other = self { false } else { true } }
}

struct ScheduledTask: Equatable, Identifiable {
  var id: String
  var title = ""
  var prompt = ""
  var enabled = true
  var schedule: Schedule
  var projectId = ""
  var threadId: String?
  var threadMode: String?
  var sendMode = "queue"
  var workspace: JSON = ["type": "root"]
  var model: JSON = .null
  var runtimeMode = "full-access"
  var interactionMode = "default"
  var createdFromThreadId: String?
  var createdFromTitle: String?
  var nextRunAt: String?
  var lastRunAt: String?
  var lastRunStatus = "never"
  var lastRunError: String?
  var lastRunQueued = false
  var lastRunInProgress = false
  var runCount = 0
  var gateScript: String?
  var webhookPath: String?
  var webhookURL: String?
  var webhookHasSecret = false
  var blockedByPolicy: String?

  /// Without a mode of its own, a task with a thread continues it and one without starts new ones.
  var mode: String { threadMode ?? (threadId == nil ? "new_thread" : "continue") }

  /// Only a run posted into a running thread can be anything but succeeded or failed at once.
  var status: String {
    if lastRunStatus != "succeeded" { return lastRunStatus }
    return lastRunQueued ? "queued" : lastRunInProgress ? "running" : "succeeded"
  }
}

extension ScheduledTask {
  init?(_ json: JSON) {
    guard let id = json["id"]?.string, let schedule = json["schedule"] else { return nil }
    self.init(id: id, schedule: Schedule(schedule))
    title = json["title"]?.string ?? ""
    prompt = json["prompt"]?.string ?? ""
    enabled = json["enabled"]?.bool ?? false
    projectId = json["projectId"]?.string ?? ""
    threadId = json["threadId"]?.string
    threadMode = json["threadMode"]?.string
    sendMode = json["sendMode"]?.string ?? "queue"
    workspace = json["workspaceStrategy"] ?? ["type": "root"]
    model = json["modelSelection"] ?? .null
    runtimeMode = json["runtimeMode"]?.string ?? "full-access"
    interactionMode = json["interactionMode"]?.string ?? "default"
    createdFromThreadId = json["createdFrom"]?["threadId"]?.string
    createdFromTitle = json["createdFrom"]?["title"]?.string
    nextRunAt = json["nextRunAt"]?.string
    lastRunAt = json["lastRunAt"]?.string
    lastRunStatus = json["lastRunStatus"]?.string ?? "never"
    lastRunError = json["lastRunError"]?.string
    lastRunQueued = json["lastRunQueued"]?.bool ?? false
    lastRunInProgress = json["lastRunInProgress"]?.bool ?? false
    runCount = json["runCount"]?.int ?? 0
    gateScript = json["gateScript"]?.string
    webhookPath = json["webhook"]?["path"]?.string
    webhookURL = json["webhook"]?["url"]?.string
    webhookHasSecret = json["webhook"]?["hasSecret"]?.bool ?? false
    blockedByPolicy = json["blockedByPolicy"]?.string
  }
}

/// How schedules and runs read.
enum ScheduleWords {
  static let weekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
  /// Monday first.
  static let weekdayOrder = [1, 2, 3, 4, 5, 6, 0]

  static func label(_ schedule: Schedule, timeZone: String? = nil, nextRunAt: String? = nil, locale: Locale = .current) -> String {
    switch schedule {
    case .webhook: return "On webhook"
    case .once(let runAt): return "Once, \(dateTime(runAt, locale: locale))"
    case .interval(let everyMs):
      let minutes = everyMs / 60_000
      return minutes == minutes.rounded() ? "Every \(Int(minutes)) min" : "Every \(Int((everyMs / 1000).rounded())) sec"
    case .fixed(let timeOfDay, let weekdays):
      let days = Set(weekdays.filter { (0...6).contains($0) }).sorted()
      let zone = zoneLabel(timeZone, at: nextRunAt).map { " \($0)" } ?? ""
      let time = self.timeOfDay(timeOfDay, locale: locale) + zone
      if days.isEmpty || days.count == 7 { return "Daily at \(time)" }
      if days == [1, 2, 3, 4, 5] { return "Weekdays at \(time)" }
      return "\(days.map { weekdayNames[$0] }.joined(separator: ", ")) at \(time)"
    case .other: return "Schedule from a newer T3 Code"
    }
  }

  /// "09:05" the way the person's Mac writes times.
  static func timeOfDay(_ text: String, locale: Locale = .current) -> String {
    let parts = text.split(separator: ":").compactMap { Int($0) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    guard parts.count == 2, let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: parts[0], minute: parts[1]))
    else { return text }
    var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
    style.timeZone = .gmt
    return date.formatted(style)
  }

  static func dateTime(_ text: String, locale: Locale = .current) -> String {
    JSON.parseDate(text).map { $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)) } ?? text
  }

  /// The server's zone as it reads beside a time: with a run, that moment's offset (PST or PDT),
  /// else the name for all year (PT).
  static func zoneLabel(_ identifier: String?, at runAt: String? = nil) -> String? {
    guard let identifier else { return nil }
    if ["Etc/UTC", "UTC", "GMT"].contains(identifier) { return "UTC" }
    guard let zone = TimeZone(identifier: identifier) else { return nil }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.timeZone = zone
    let date = runAt.flatMap(JSON.parseDate)
    formatter.dateFormat = date == nil ? "v" : "zzz"
    return formatter.string(from: date ?? .now)
  }

  /// When the next run is, from now.
  static func next(_ runAt: String?, now: Date = .now) -> String {
    guard let date = runAt.flatMap(JSON.parseDate) else { return "Not scheduled" }
    let seconds = date.timeIntervalSince(now)
    if seconds <= 0 { return Wording.ago(date, now: now) }
    let minutes = Int((seconds / 60).rounded(.up))
    if minutes < 2 { return "in under a minute" }
    if minutes < 60 { return "in \(minutes)m" }
    let hours = Int((Double(minutes) / 60).rounded())
    if hours < 24 { return "in \(hours)h" }
    return "in \(Int((Double(hours) / 24).rounded()))d"
  }

  /// The line under a task's name: its schedule, then what happens next.
  static func line(_ task: ScheduledTask, timeZone: String?, now: Date = .now, locale: Locale = .current) -> String {
    let next =
      task.blockedByPolicy
      ?? (!task.enabled
        ? "Paused"
        : task.schedule.isWebhook
          ? "Listening" : task.nextRunAt == nil ? "Not scheduled" : "Next run \(self.next(task.nextRunAt, now: now))")
    return "\(label(task.schedule, timeZone: timeZone, nextRunAt: task.nextRunAt, locale: locale)) · \(next)"
  }

  /// Nil for a task that never ran.
  static func status(_ status: String) -> String? {
    switch status {
    case "never": nil
    case "queued": "Queued"
    case "running": "Running"
    case "succeeded": "Succeeded"
    case "failed": "Failed"
    default: status.capitalized
    }
  }

  static func delivery(_ outcome: String, pendingWindow: Bool = false) -> String {
    switch outcome {
    case "accepted": pendingWindow ? "Opened window" : "Ran"
    case "dispatch_failed": "Run failed"
    case "duplicate": "Duplicate"
    case "coalesced": "Coalesced"
    case "filtered": "Filtered"
    case "rejected_signature": "Bad signature"
    case "disabled": "Task paused"
    case "rate_limited": "Rate limited"
    case "expired": "Too old"
    default: outcome.replacingOccurrences(of: "_", with: " ")
    }
  }
}

struct ScheduleTemplate: Identifiable {
  let id: String
  let title: String
  let prompt: String
  let cadence: String
  let schedule: Schedule

  static let all = [
    ScheduleTemplate(
      id: "dependency-check", title: "Nightly dependency check", prompt: "Update outdated dependencies and open a PR if tests pass.",
      cadence: "Daily at 02:00", schedule: .fixed(timeOfDay: "02:00", weekdays: [0, 1, 2, 3, 4, 5, 6])),
    ScheduleTemplate(
      id: "triage-issues", title: "Triage new issues", prompt: "Label and summarize issues opened since yesterday.",
      cadence: "Weekdays at 09:30", schedule: .fixed(timeOfDay: "09:30", weekdays: [1, 2, 3, 4, 5])),
    ScheduleTemplate(
      id: "flaky-tests", title: "Watch flaky tests", prompt: "Rerun the flaky suite and report tests that failed twice.",
      cadence: "Every 6 hours", schedule: .interval(everyMs: 6 * 60 * 60_000)),
  ]
}

/// Where a webhook is called. The address is only shown and copied.
struct WebhookAddress: Equatable {
  var address: String
  var note: String?

  init(path: String, url: String?, server: URL) {
    if let url {
      (address, note) = (url, nil)
      return
    }
    let resolved = URL(string: path, relativeTo: server)?.absoluteURL
    address = resolved?.absoluteString ?? path
    note =
      Self.isLoopback(resolved?.host())
      ? "Only this computer can call this address. Link T3 Connect for a public URL."
      : "Works wherever this server’s address is reachable, for example over Tailscale or your own proxy. Link T3 Connect for a public URL."
  }

  private static func isLoopback(_ host: String?) -> Bool {
    guard let host = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else { return false }
    return host == "localhost" || host == "::1" || host.hasPrefix("127.") || host.hasSuffix(".localhost")
  }
}
