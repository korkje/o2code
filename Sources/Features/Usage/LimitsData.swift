import Foundation
import T3Kit

// The limits T3 reports: on each agent's status, and by hubs and quota sources.

struct LimitWindow: Equatable {
  enum Kind: String, CaseIterable { case session, weekly, monthly, other }

  var id: String
  var kind: Kind
  var label: String
  var usedPercent: Double
  var resetsAt: Date?
  var durationMinutes: Int?
}

struct ResetCredits: Equatable {
  struct Option: Equatable {
    var creditId: String
    var label: String
    var description: String
    var count: Int
    var expiresAt: Date?
  }

  var count: Int
  var nextExpiresAt: Date?
  var nextCreditId: String?
  /// Present when the resets differ in what they refill.
  var options: [Option]?
}

struct Limits: Equatable {
  enum Unavailable: String { case unsupported, probeFailed }

  var checkedAt: Date
  var windows: [LimitWindow] = []
  var fingerprint: String?
  var resetCredits: ResetCredits?
  var externalUsage: ExternalUsage?
  var needsUsageAccess = false
  var unavailable: Unavailable?
  var message: String?
}

struct ExternalUsage: Equatable {
  var label: String
  var url: String
}

/// An agent on one server, as far as limits go.
struct LimitProvider: Equatable {
  var instanceId: String
  var driver: String
  var displayName: String?
  var enabled = true
  var installed = true
  var available = true
  var signedOut = false
  /// Spends a ChatGPT plan that other apps share.
  var sharesChatGpt = false
  var email: String?
  var plan: String?
  var workspaceId: String?
  /// Where the agent sends its requests, which names the hub it goes through.
  var endpoint: String?
  var limits: Limits?
}

struct HubAccount: Equatable {
  var id: String
  var driver: String
  var email: String?
  var plan: String?
  var workspaceId: String?
  var models: [String]?
  var limits: Limits
}

struct QuotaAccount: Equatable {
  var id: String
  var label: String
  var instanceId: String?
  var windows: [LimitWindow]
}

struct LimitSource: Equatable {
  var id: String
  var kind: String
  var label: String
  var origin: String?
  var endpoint: String?
  var checkedAt: Date
  var accounts: [HubAccount] = []
  var quotaAccounts: [QuotaAccount] = []
  var unreadProviders: [String] = []
  var error: String?
}

/// What one server says about limits.
struct LimitEnvironment: Equatable {
  var id: String
  var label: String
  var providers: [LimitProvider] = []
  var sources: [LimitSource] = []
}

/// What a redeemed reset credit is taken from.
enum RedeemTarget: Equatable {
  case instance(String, creditId: String?)
  case hub(sourceId: String, accountId: String, creditId: String)

  var json: JSON {
    switch self {
    case .instance(let id, let credit):
      credit.map { ["instanceId": .string(id), "creditId": .string($0)] } ?? ["instanceId": .string(id)]
    case .hub(let source, let account, let credit):
      ["sourceId": .string(source), "accountId": .string(account), "creditId": .string(credit)]
    }
  }
}

extension LimitWindow {
  init?(_ json: JSON) {
    guard let id = json["id"]?.string, let kind = json["kind"]?.string.flatMap(Kind.init(rawValue:)),
      let label = json["label"]?.string, let used = json["usedPercent"]?.number
    else { return nil }
    self.init(
      id: id, kind: kind, label: label, usedPercent: used, resetsAt: json["resetsAt"]?.date,
      durationMinutes: json["windowDurationMins"]?.int)
  }
}

extension Limits {
  init?(_ json: JSON) {
    guard let checked = json["checkedAt"]?.date else { return nil }
    let credits = json["resetCredits"].flatMap { credits -> ResetCredits? in
      guard let count = credits["availableCount"]?.int else { return nil }
      return ResetCredits(
        count: count, nextExpiresAt: credits["nextExpiresAt"]?.date, nextCreditId: credits["nextCreditId"]?.string,
        options: credits["options"]?.array.map { options in
          options.compactMap { option in
            guard let id = option["creditId"]?.string, let label = option["label"]?.string,
              let count = option["availableCount"]?.int
            else { return nil }
            return ResetCredits.Option(
              creditId: id, label: label, description: option["description"]?.string ?? "", count: count,
              expiresAt: option["expiresAt"]?.date)
          }
        })
    }
    let external = json["externalUsage"].flatMap { external -> ExternalUsage? in
      guard let label = external["label"]?.string, let url = external["url"]?.string else { return nil }
      return ExternalUsage(label: label, url: url)
    }
    self.init(
      checkedAt: checked, windows: (json["windows"]?.array ?? []).compactMap(LimitWindow.init),
      fingerprint: json["credentialFingerprint"]?.string, resetCredits: credits, externalUsage: external,
      needsUsageAccess: json["needsUsageAccess"]?.bool ?? false,
      unavailable: json["unavailable"]?["reason"]?.string.flatMap(Unavailable.init(rawValue:)),
      message: json["unavailable"]?["message"]?.string)
  }
}

extension LimitProvider {
  init?(_ json: JSON) {
    guard let id = json["instanceId"]?.string, let driver = json["driver"]?.string else { return nil }
    let auth = json["auth"]
    self.init(
      instanceId: id, driver: driver, displayName: json["displayName"]?.string, enabled: json["enabled"]?.bool ?? false,
      installed: json["installed"]?.bool ?? false, available: json["availability"]?.string != "unavailable",
      signedOut: auth?["status"]?.string == "unauthenticated",
      sharesChatGpt: auth?["status"]?.string == "authenticated" && auth?["subscriptionSharing"]?.bool == true, email: auth?["email"]?.string, plan: auth?["label"]?.string,
      workspaceId: auth?["workspaceId"]?.string, endpoint: auth?["endpoint"]?.string, limits: json["usageLimits"].flatMap(Limits.init))
  }
}

extension LimitSource {
  init?(_ json: JSON) {
    guard let id = json["id"]?.string, let kind = json["kind"]?.string, kind == "cliproxy" || kind == "http",
      let label = json["label"]?.string, let checked = json["checkedAt"]?.date
    else { return nil }
    let accounts = (json["accounts"]?.array ?? []).compactMap { account -> HubAccount? in
      guard let id = account["id"]?.string, let driver = account["driver"]?.string,
        let limits = account["usageLimits"].flatMap(Limits.init)
      else { return nil }
      return HubAccount(
        id: id, driver: driver, email: account["email"]?.string, plan: account["plan"]?.string,
        workspaceId: account["workspaceId"]?.string, models: account["models"]?.array?.compactMap(\.string), limits: limits)
    }
    let quotas = (json["quotaAccounts"]?.array ?? []).compactMap { account -> QuotaAccount? in
      guard let id = account["id"]?.string, let label = account["label"]?.string else { return nil }
      return QuotaAccount(
        id: id, label: label, instanceId: account["providerInstanceId"]?.string,
        windows: (account["windows"]?.array ?? []).compactMap(LimitWindow.init))
    }
    self.init(
      id: id, kind: kind, label: label, origin: json["origin"]?.string, endpoint: json["endpoint"]?.string,
      checkedAt: checked, accounts: accounts, quotaAccounts: quotas,
      unreadProviders: (json["unreadProviders"]?.array ?? []).compactMap(\.string), error: json["error"]?.string)
  }
}
