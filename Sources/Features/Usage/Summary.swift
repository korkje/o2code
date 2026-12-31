import Foundation
import T3Kit

// What `server.getUsageSummary` answers, read the way T3 decodes it: a bucket or source of a kind
// this app doesn't know is left out, and everything else stays.

/// T3's usage contract. Answers since `mergeSince` can still be added to newer ones.
let usageContractVersion = 6
let usageMergeSince = 4

/// Where usage came from, in T3's order.
enum Provider: String, CaseIterable, Hashable {
  case claude, codex, grok, cursor, opencode, antigravity, pi, muse, githubCopilot

  var label: String {
    switch self {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .grok: "Grok Build (legacy ACP)"
    case .cursor: "Grok Build"
    case .opencode: "OpenCode"
    case .antigravity: "Antigravity"
    case .pi: "Pi"
    case .muse: "Muse Code"
    case .githubCopilot: "GitHub Copilot"
    }
  }

  /// The name of the agent's driver, which its icon goes by.
  var driver: String { self == .claude ? "claudeAgent" : rawValue }

  init?(driver: String) {
    self.init(rawValue: driver == "claudeAgent" ? "claude" : driver)
  }
}

struct Totals: Equatable {
  var uncached = 0
  var cached = 0
  var creation = 0
  var output = 0
  /// Part of `output`, so it is never added again.
  var reasoning = 0

  var all: Int { uncached + cached + creation + output }
  var input: Int { uncached + cached + creation }

  static func + (left: Totals, right: Totals) -> Totals {
    Totals(
      uncached: left.uncached + right.uncached, cached: left.cached + right.cached, creation: left.creation + right.creation,
      output: left.output + right.output, reasoning: left.reasoning + right.reasoning)
  }
}

struct CategoryCost: Equatable {
  var input = 0.0
  var cacheRead = 0.0
  var cacheWrite = 0.0
  var output = 0.0

  var sum: Double { input + cacheRead + cacheWrite + output }
}

enum CostSource: String { case providerReported, modelPriced, unpriced }

struct Bucket: Equatable {
  var day: String
  var hourStart: String?
  var provider: Provider
  var model: String
  var sourcePath: String?
  var totals: Totals
  var cost: Double
  var cacheSavings: Double
  var pricedCached: Int?
  var category: CategoryCost?
  var fast: Double?
  var ultrafast: Double?
  var premium: Double?
  var costSource: CostSource
  var records: Int
  var unpricedRecords: Int
  var unpricedTokens: Int?
}

struct Fingerprint: Equatable {
  var hostId: String
  var provider: Provider
  var path: String
  var volumeId: String
  var physicalId: String?
}

struct Source: Equatable {
  enum Status: String { case ok, missing, partial, failed }

  var fingerprint: Fingerprint
  var status: Status
  var malformed = 0
  var sessions = 0
  var message: String?
  var refreshing = false
}

/// An agent the server may read only once a person said so.
struct AccessRequest: Equatable {
  var instanceId: String
  var driver: String
}

struct Summary: Equatable {
  var version: Int
  var readAt: Date
  var sinceDay: String
  var untilDay: String
  var buckets: [Bucket]
  var sources: [Source]
  /// When the price table was fetched, for the footnote.
  var pricedAt: Date?
  var pricingStatus = "unavailable"
  var modelFilter: JSON?
  var accessRequests: [AccessRequest] = []
  var revision: String?
  var notModified = false

  /// The answer with the buckets it left out because they match what was already read.
  func hydrated(from base: Summary?) -> Summary {
    guard notModified, let base, revision != nil, base.revision == revision else { return self }
    var copy = self
    copy.buckets = base.buckets
    copy.notModified = false
    return copy
  }
}

extension Summary {
  init?(_ json: JSON) {
    guard let version = json["contractVersion"]?.int, let since = json["sinceDay"]?.string, let until = json["untilDay"]?.string
    else { return nil }
    self.init(
      version: version, readAt: json["readAt"]?.date ?? .distantPast, sinceDay: since, untilDay: until,
      buckets: (json["buckets"]?.array ?? []).compactMap(Bucket.init),
      sources: (json["sources"]?.array ?? []).compactMap(Source.init),
      pricedAt: json["pricing"]?["fetchedAt"]?.date, pricingStatus: json["pricing"]?["status"]?.string ?? "unavailable",
      modelFilter: json["modelFilter"],
      accessRequests: (json["accessRequests"]?.array ?? []).compactMap { request in
        guard let id = request["instanceId"]?.string, let driver = request["driver"]?.string else { return nil }
        return AccessRequest(instanceId: id, driver: driver)
      },
      revision: json["revision"]?.string, notModified: json["notModified"]?.bool ?? false)
  }
}

extension Bucket {
  init?(_ json: JSON) {
    guard let day = json["day"]?.string, let provider = json["provider"]?.string.flatMap(Provider.init(rawValue:)),
      let model = json["model"]?.string, let totals = json["totals"], let cost = json["costUsd"]?.number,
      let source = json["costSource"]?.string.flatMap(CostSource.init(rawValue:)), let records = json["records"]?.int
    else { return nil }
    let category = json["categoryCostUsd"].map {
      CategoryCost(
        input: $0["input"]?.number ?? 0, cacheRead: $0["cacheRead"]?.number ?? 0,
        cacheWrite: $0["cacheWrite"]?.number ?? 0, output: $0["output"]?.number ?? 0)
    }
    self.init(
      day: day, hourStart: json["hourStart"]?.string, provider: provider, model: model, sourcePath: json["sourcePath"]?.string,
      totals: Totals(
        uncached: totals["uncachedInputTokens"]?.int ?? 0, cached: totals["cachedInputTokens"]?.int ?? 0,
        creation: totals["cacheCreationTokens"]?.int ?? 0, output: totals["outputTokens"]?.int ?? 0,
        reasoning: totals["reasoningTokens"]?.int ?? 0),
      cost: cost, cacheSavings: json["cacheSavingsUsd"]?.number ?? 0, pricedCached: json["pricedCachedInputTokens"]?.int,
      category: category, fast: json["fastCostUsd"]?.number, ultrafast: json["ultrafastCostUsd"]?.number,
      premium: json["speedPremiumUsd"]?.number, costSource: source, records: records,
      unpricedRecords: json["unpricedRecords"]?.int ?? 0, unpricedTokens: json["unpricedTokens"]?.int)
  }
}

extension Source {
  init?(_ json: JSON) {
    guard let print = json["fingerprint"], let provider = print["provider"]?.string.flatMap(Provider.init(rawValue:)),
      let path = print["resolvedHomePath"]?.string, let status = json["status"]?.string.flatMap(Status.init(rawValue:))
    else { return nil }
    self.init(
      fingerprint: Fingerprint(
        hostId: print["hostId"]?.string ?? "", provider: provider, path: path, volumeId: print["volumeId"]?.string ?? "",
        physicalId: print["physicalSourceId"]?.string),
      status: status, malformed: json["malformedRecords"]?.int ?? 0, sessions: json["distinctSessions"]?.int ?? 0,
      message: json["message"]?.string, refreshing: json["refreshing"]?.bool ?? false)
  }
}
