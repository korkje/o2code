import Foundation
import T3Kit

/// What T3 Code says about a provider, in its words.
struct Summary: Equatable {
  enum Tone { case good, warning, danger, muted }
  var headline: String
  var detail: String?
}

enum Status {
  /// The first check of an installed program has not come back yet.
  static func isCheckPending(_ provider: Provider) -> Bool {
    !provider.installed && provider.status == "warning" && provider.authStatus == "unknown"
  }

  static func authLabel(_ provider: Provider) -> String? {
    if provider.authType == "customEndpoint" { return "Custom API endpoint" }
    if let label = provider.authLabel, label == Driver.named(provider.driver).map({ "\($0.label) account" }) { return nil }
    guard let label = provider.authLabel else { return provider.authType }
    // "ChatGPT Pro 200 Subscription" names a plan without its last word; "Claude Subscription" doesn't.
    if let match = label.wholeMatch(of: /(\S+ \S.*) Subscription/) { return String(match.1) }
    return label
  }

  /// Antigravity's check finds the program, not the Google sign-in.
  private static func isSignInUnchecked(_ provider: Provider) -> Bool {
    provider.driver == "antigravity" && provider.installed && provider.status == "warning" && provider.authStatus == "unknown"
      && [nil, "oauth-personal", "oauth-business"].contains(provider.authType)
  }

  static func summary(_ provider: Provider?) -> Summary {
    guard let provider else {
      return Summary(headline: "Checking provider status", detail: "Waiting for the server to report installation and authentication details.")
    }
    if provider.enabled, !provider.isAvailable {
      return Summary(headline: "Unavailable", detail: provider.unavailableReason ?? provider.message)
    }
    if provider.enabled, provider.status == "disabled" { return Summary(headline: "Not checked yet") }
    if !provider.enabled {
      return Summary(headline: "Off", detail: provider.message ?? "Turn this provider on to use it in new threads.")
    }
    if provider.driver != "acpRegistry", isCheckPending(provider) {
      return Summary(headline: "Checking provider status", detail: provider.message)
    }
    if !provider.installed {
      return Summary(headline: "Not installed", detail: provider.message ?? "This provider's command-line tool wasn't found.")
    }
    if provider.authStatus == "unauthenticated" {
      return Summary(headline: authLabel(provider).map { "Not signed in · \($0)" } ?? "Not signed in", detail: provider.message)
    }
    if isSignInUnchecked(provider) { return Summary(headline: "Sign-in not checked", detail: provider.message) }
    if provider.status == "warning" {
      return Summary(headline: "Needs attention", detail: provider.message ?? "The provider is installed, but the server could not fully verify it.")
    }
    if provider.status == "error" {
      return Summary(headline: "Unavailable", detail: provider.message ?? "The provider failed its startup checks.")
    }
    if provider.authStatus == "authenticated" {
      return Summary(headline: authLabel(provider).map { "Signed in · \($0)" } ?? "Signed in", detail: provider.message)
    }
    return Summary(headline: "Ready", detail: provider.message)
  }

  static func tone(_ provider: Provider?, enabled: Bool) -> Summary.Tone {
    guard enabled, let provider, provider.driver == "acpRegistry" || !isCheckPending(provider) else { return .muted }
    if !provider.isAvailable { return .danger }
    if isSignInUnchecked(provider) { return .muted }
    return switch provider.status {
    case "ready": .good
    case "warning": .warning
    // Not set up yet is a step to take, not a failure.
    case "error": !provider.installed || provider.authStatus == "unauthenticated" ? .warning : .danger
    default: .muted
    }
  }

  static func versionLabel(_ version: String?) -> String? {
    guard let version, !version.isEmpty else { return nil }
    if let match = version.wholeMatch(of: /agy_acp_server_(\d{4})(\d{2})(\d{2})_\d+(?:_(\w+))?/) {
      return "\(match.1)-\(match.2)-\(match.3)" + (match.4.map { " \($0)" } ?? "")
    }
    return version.first?.isNumber == true ? "v\(version)" : version
  }

  // MARK: Updates

  struct Advisory: Equatable {
    var title: String
    var detail: String?
    var updateCommand: String?
    var isStrong = false
    var targetVersion: String?
  }

  static func advisory(_ provider: Provider, showCompatibility: Bool = true) -> Advisory? {
    let version = provider.versionAdvisory
    let compatibility = provider.compatibility
    let latest = compatibility?["latestVersionStatus"]?.string
    let latestIsIncompatible = latest == "broken" || latest == "unsupported"
    let titles = ["graceful": "Limited support", "unsupported": "Unsupported version", "broken": "Known broken version"]
    if showCompatibility, let status = provider.compatibilityStatus, let title = titles[status] {
      let target = compatibility?["recommendedVersion"]?.string
      let recommendation = versionLabel(target) ?? compatibility?["recommendedRange"]?.string
      let isAlreadyLatest = version?["status"]?.string == "current"
      return Advisory(
        title: title,
        detail: compatibility?["message"]?.string ?? recommendation.map { "Use \($0) for full support." } ?? "Update for full support.",
        updateCommand: target != nil || latestIsIncompatible || isAlreadyLatest ? nil : version?["updateCommand"]?.string,
        isStrong: status != "graceful", targetVersion: target)
    }
    guard let version, let status = version["status"]?.string, status != "current", status != "unknown", !latestIsIncompatible
    else { return nil }
    let current = versionLabel(version["currentVersion"]?.string)
    let next = versionLabel(version["latestVersion"]?.string)
    return Advisory(
      title: "Update available",
      detail: version["message"]?.string ?? current.flatMap { from in next.map { "\(from) → \($0)" } } ?? next,
      updateCommand: version["updateCommand"]?.string)
  }

  static func canUpdate(_ provider: Provider) -> Bool {
    let latest = provider.compatibility?["latestVersionStatus"]?.string
    return provider.enabled && latest != "broken" && latest != "unsupported"
      && provider.versionAdvisory?["status"]?.string == "behind_latest" && provider.versionAdvisory?["canUpdate"]?.bool == true
  }

  /// npm can install a launcher without its platform package, which the launcher then reports.
  private static func needsReinstall(_ provider: Provider) -> String? {
    let latest = provider.compatibility?["latestVersionStatus"]?.string
    guard provider.installed, provider.status == "error", provider.version == nil,
      provider.message?.contains("Missing optional dependency") == true, latest != "broken", latest != "unsupported",
      provider.versionAdvisory?["canUpdate"]?.bool == true
    else { return nil }
    return provider.versionAdvisory?["updateCommand"]?.string.flatMap { $0.isEmpty ? nil : $0 }
  }

  struct Version: Equatable {
    var advisory: Advisory?
    var progress: String?
    var problem: String?
    var restartNotice: String?
    /// The update button, when T3 Code can run it.
    var run: (label: String, targetVersion: String?)?

    static func == (a: Version, b: Version) -> Bool {
      a.advisory == b.advisory && a.progress == b.progress && a.problem == b.problem && a.restartNotice == b.restartNotice
        && a.run?.label == b.run?.label && a.run?.targetVersion == b.run?.targetVersion
    }
  }

  static func version(_ provider: Provider, enabled: Bool, dispatching: Bool = false) -> Version {
    let isUpdating = dispatching || ["queued", "running"].contains(provider.updateStatus ?? "")
    var advisory = advisory(provider, showCompatibility: enabled)
    var isReinstall = false
    if enabled, advisory == nil, let command = needsReinstall(provider) {
      isReinstall = true
      advisory = Advisory(
        title: "Reinstall needed", detail: "This installation is missing files it needs to start. Reinstall it to fix it.",
        updateCommand: command, isStrong: true)
    }
    var state = Version(advisory: advisory)
    let message = provider.updateState?["message"]?.string
    if isUpdating {
      state.progress = (["queued", "running"].contains(provider.updateStatus ?? "") ? message : nil) ?? "Starting update"
    } else {
      if provider.updateStatus == "failed" || provider.updateStatus == "unchanged" { state.problem = message }
      if enabled, provider.updateStatus == "succeeded", let installed = provider.installedVersion, let running = provider.version,
        installed != running
      {
        state.restartNotice = message
      }
    }
    if let advisory {
      if let target = advisory.targetVersion {
        if provider.compatibility?["message"]?.string?.isEmpty == false, provider.versionAdvisory?["canInstallVersion"]?.bool == true {
          state.run = ("Install \(versionLabel(target) ?? target)", target)
        }
      } else if isReinstall || canUpdate(provider) {
        state.run = (isReinstall ? "Reinstall" : "Update Now", nil)
      }
    }
    return state
  }
}
