import Foundation
import T3Kit

/// What a thread says above the message box about the agent it talks to.
struct ProviderNotice: Equatable {
  var title: String
  var message: String
  /// Set when a provider isn't set up yet and can be from here.
  var needsSetup = false
  /// Stays dismissed while nothing about it changes.
  var key: String
}

enum Banners {
  private static func incompatibility(_ provider: Provider) -> String? {
    if provider.status == "error", provider.authStatus == "unauthenticated" { return nil }
    let status = provider.compatibilityStatus
    return status == "broken" || (provider.status == "ready" && status == "unsupported") ? status : nil
  }

  private static func key(_ provider: Provider) -> String? {
    if provider.status == "disabled" { return nil }
    let parts: [String]
    if let status = incompatibility(provider) {
      parts = [provider.id, status, provider.version ?? "", provider.compatibility?["message"]?.string ?? ""]
    } else {
      if provider.status == "ready" { return nil }
      // Antigravity checks credentials when a session starts, so not knowing yet is no failure.
      if provider.driver == "antigravity", provider.installed, provider.status == "warning", provider.authStatus == "unknown" {
        return nil
      }
      parts = [provider.id, provider.status, provider.authStatus, provider.message ?? ""]
    }
    return parts.joined(separator: "\u{0}")
  }

  static func notice(_ provider: Provider, machine: String) -> ProviderNotice? {
    guard let key = key(provider) else { return nil }
    let label = Driver.named(provider.driver)?.label ?? provider.driver
    let name = provider.displayName?.trimmingCharacters(in: .whitespaces) ?? label
    let missing = !provider.installed && provider.canInstall
    let signedOut = provider.authStatus == "unauthenticated" && provider.canAuthenticate
    if !Status.isCheckPending(provider), missing || signedOut {
      return ProviderNotice(
        title: missing ? "\(name) is not set up on \(machine)" : "\(name) is not signed in on \(machine)",
        message: missing ? "Install it and sign in. It takes about a minute." : "Sign in to use it here.",
        needsSetup: true, key: key)
    }
    let title: String
    if provider.authStatus == "unauthenticated" {
      title = "\(name) is unauthenticated"
    } else if let status = incompatibility(provider) {
      let version = Status.versionLabel(provider.version).map { " \($0)" } ?? ""
      title = "\(name)\(version) is \(status == "broken" ? "known to be broken" : "unsupported")"
    } else {
      title = "\(name) provider status"
    }
    return ProviderNotice(title: title, message: message(provider, name: name, label: label), key: key)
  }

  private static func message(_ provider: Provider, name: String, label: String) -> String {
    if provider.authStatus != "unauthenticated", provider.compatibilityStatus == "broken",
      let message = provider.compatibility?["message"]?.string
    {
      return message
    }
    if let message = provider.message { return message }
    let hasSetup = provider.driver == "antigravity" || provider.canAuthenticate || provider.canInstall
    if !provider.installed, hasSetup { return "Open provider setup to install \(label) on this machine." }
    if provider.authStatus == "unauthenticated" {
      if !hasSetup { return "Sign in via the CLI to authenticate again." }
      return provider.driver == "antigravity" ? "Open provider setup to sign in with Google." : "Open provider setup to sign in."
    }
    return switch provider.status {
    case "ready": "No models are available for this provider."
    case "error": "\(name) provider is unavailable."
    default: "\(name) provider has limited availability."
    }
  }

  // MARK: Usage limits

  /// A turn the provider's limit stopped, and what T3 may do when it resets.
  struct Limit: Equatable {
    var runID: String
    var resetAt: Date?
    /// The reset time as the server wrote it, which changes to the recovery name it by.
    var resetText: String?
    var code: String?
    var autoResume = false
    var snooze = false
    /// Waiting for a reset makes sense only when one is still ahead of the stop.
    var canSchedule = false

    /// A ChatGPT workspace's own limit, which only its admin can raise.
    var isWorkspaceLimit: Bool { code == "subscription_sharing_workplace_individual_usage_limit_exceeded" }

    func title() -> String { isWorkspaceLimit || code == "subscription_sharing_usage_limit_exceeded" || code?.hasPrefix("chatgpt") == true ? "ChatGPT usage limit reached" : "Usage limit reached" }

    func description(now: Date) -> String {
      if isWorkspaceLimit { return "You’ve reached your workspace’s limit for using your ChatGPT plan in other apps." }
      guard let resetAt else { return "Reset time unavailable; retry manually" }
      let time = Banners.upcoming(resetAt, now: now)
      if autoResume, canSchedule, resetAt > now { return "Resumes \(time)" }
      return resetAt <= now ? "Reset \(time)" : "Resets \(time)"
    }
  }

  /// OpenAI fixed this wording. The person sends it themselves.
  static let adminRequest =
    "I've reached the limit for using my ChatGPT plan in T3 Code. Could you increase our workspace's usage limits so I can continue?\n\nGo to admin.openai.com → Workspace → Usage limits. Thank you!"

  static func upcoming(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(date, inSameDayAs: now) { return "at \(time)" }
    return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) + " at \(time)"
  }

  /// The thread's last turn, when a usage limit ended it. `items` are its rows as the server sends them.
  static func limit(runs: [JSON], items: [JSON], recovery: JSON?) -> Limit? {
    let ran = runs.filter { run in
      let status = run["status"]?.string
      return status != "queued" && status != "rolled_back" && !(status == "cancelled" && run["startedAt"]?.string == nil)
    }
    guard let last = ran.max(by: { ($0["ordinal"]?.number ?? 0) < ($1["ordinal"]?.number ?? 0) }),
      last["status"]?.string == "failed", let runID = last["id"]?.string
    else { return nil }
    let failures = items.filter { $0["type"]?.string == "error" && $0["runId"]?.string == runID && $0["failure"] != nil }
    guard let failure = failures.max(by: { ($0["ordinal"]?.number ?? 0) < ($1["ordinal"]?.number ?? 0) })?["failure"],
      failure["class"]?.string == "usage_limit"
    else { return nil }
    var limit = Limit(runID: runID, resetAt: failure["resetAt"]?.date, resetText: failure["resetAt"]?.string, code: failure["code"]?.string)
    let stopped = last["completedAt"]?.date ?? last["requestedAt"]?.date
    limit.canSchedule = limit.resetAt.map { reset in stopped.map { reset > $0 } ?? true } ?? false
    if let recovery, recovery["runId"]?.string == runID, recovery["resetAt"]?.date == limit.resetAt {
      limit.autoResume = recovery["autoResume"]?.bool == true
      limit.snooze = recovery["snooze"]?.bool == true
    }
    return limit
  }
}
