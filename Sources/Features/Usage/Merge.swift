import Foundation

// T3's `usageMerge`: answers from several servers added up, with a transcript folder that more
// than one of them reads counted once.

/// One server's answer.
struct EnvironmentUsage {
  var id: String
  var label: String
  var summary: Summary
}

struct ModelKey: Hashable {
  var provider: Provider
  var model: String
}

struct Spend: Equatable {
  var cost = 0.0
  var tokens = 0
}

struct ProviderTotals: Equatable {
  var provider: Provider
  var cost = 0.0
  var tokens = 0
  var records = 0
  var sessions = 0
  var costShare = 0.0
  var tokenShare = 0.0
}

struct ModelTotals: Equatable, Identifiable {
  var provider: Provider
  var model: String
  var cost = 0.0
  var totals = Totals()
  var records = 0
  var unpricedRecords = 0
  var unpricedTokens = 0.0
  var costShare = 0.0
  var tokenShare = 0.0
  var savings = CacheSavings()

  var id: ModelKey { ModelKey(provider: provider, model: model) }
  var tokens: Int { totals.all }
  /// Without a rate for any record the cost is unknown and is never shown as a dollar figure.
  var isCostUnknown: Bool { records > 0 && unpricedRecords >= records }
  var isCostPartial: Bool { unpricedRecords > 0 && !isCostUnknown }

  /// Nil when the cost is unknown; such a model still has a share of the tokens.
  func share(of metric: Metric) -> Double? {
    metric == .tokens ? tokenShare : isCostUnknown ? nil : costShare
  }

  /// Cache writes count as misses, since that input was processed in full.
  var cacheHitRate: Double? { totals.input == 0 ? nil : Double(totals.cached) / Double(totals.input) }

  var costPerMillion: Double? {
    let priced = Double(tokens) - unpricedTokens
    return priced <= 0 || isCostUnknown ? nil : cost / priced * 1_000_000
  }
}

/// A day, or an hour of the last twenty-four.
struct PeriodTotals: Equatable, Identifiable {
  /// The day, or the instant the hour starts.
  var id: String
  var day: String
  var cost = 0.0
  var tokens = 0
  var byProvider: [Provider: Spend] = [:]
  var byModel: [ModelKey: Spend] = [:]
}

/// What the cache saved, and whether the prices to know it were there.
struct CacheSavings: Equatable {
  enum Status: Equatable { case complete, partial, unavailable }

  private var hasRecords = false
  private var hasPriced = false
  private var hasUnknown = false
  private(set) var amount = 0.0

  mutating func add(_ bucket: Bucket) {
    if bucket.records > 0 { hasRecords = true }
    let cached = bucket.totals.cached
    if cached == 0 { return }
    amount += bucket.cacheSavings
    if let priced = bucket.pricedCached {
      if priced > 0 { hasPriced = true }
      if priced < cached { hasUnknown = true }
      return
    }
    // Older answers price savings only for records split by category, so unsplit cost is unknown.
    let known =
      bucket.unpricedRecords == 0
      && (bucket.category.map { bucket.cost - $0.sum < 1e-5 } ?? (bucket.costSource == .modelPriced))
    if known || bucket.cacheSavings != 0 { hasPriced = true }
    if !known { hasUnknown = true }
  }

  var status: Status {
    !hasRecords ? .unavailable : !hasUnknown ? .complete : hasPriced ? .partial : .unavailable
  }

  var text: String {
    switch status {
    case .unavailable: "Unavailable"
    case .partial: "\(Format.usd(amount)) (partial)"
    case .complete: Format.usd(amount)
    }
  }
}

struct ContractMismatch: Equatable {
  var environmentId: String
  var label: String
  var serverIsBehind: Bool
  var version: Int

  var text: String {
    serverIsBehind
      ? "\(label) runs an older server version and is excluded from totals."
      : "This client is older than the server on \(label); its usage is excluded from totals."
  }
}

struct MergedUsage {
  var cost = 0.0
  var totals = Totals()
  var records = 0
  var sessions = 0
  var providers: [ProviderTotals] = []
  var models: [ModelTotals] = []
  var daily: [PeriodTotals] = []
  var hourly: [PeriodTotals] = []
  var savings = CacheSavings()
  var providerReportedShare = 0.0
  var modelPricedShare = 0.0
  var unpricedShare = 0.0
  var categoryCost = CategoryCost()
  /// Cost no server could split by type.
  var unsplitCost = 0.0
  var standardCost = 0.0
  var fastCost = 0.0
  var ultrafastCost = 0.0
  var speedPremium = 0.0
  var duplicates: [String] = []
  var contributing: [String] = []
  var mismatches: [ContractMismatch] = []

  var tokens: Int { totals.all }
}

enum Merge {
  private struct SourceKey: Hashable {
    var environment: Int
    var source: Int
  }

  /// Sources are one folder when either their old key or their physical id matches. The id joins a
  /// folder read natively by Windows and through WSL, where path and volume both differ.
  static func identity(_ fingerprints: [Fingerprint]) -> (Fingerprint) -> String {
    var parent: [String: String] = [:]
    func legacy(_ print: Fingerprint) -> String {
      [print.hostId, print.provider.rawValue, print.path, print.volumeId].joined(separator: " ")
    }
    func find(_ key: String) -> String {
      var key = key
      while let next = parent[key], next != key { key = next }
      return key
    }
    for print in fingerprints {
      guard let physical = print.physicalId else { continue }
      let left = find(legacy(print))
      let right = find("\u{0}\(print.provider.rawValue)\u{0}\(physical)")
      if left != right { parent[left] = right }
    }
    return { find(legacy($0)) }
  }

  private static func buckets(of source: Source, in summary: Summary) -> [Int] {
    let alone = summary.sources.filter { $0.fingerprint.provider == source.fingerprint.provider }.count == 1
    return summary.buckets.indices.filter {
      let bucket = summary.buckets[$0]
      return bucket.provider == source.fingerprint.provider
        && (bucket.sourcePath == source.fingerprint.path || (bucket.sourcePath == nil && alone))
    }
  }

  private static func cell(_ bucket: Bucket) -> [String] {
    [bucket.day, bucket.hourStart ?? "", bucket.provider.rawValue, bucket.model]
  }

  static func usage(_ environments: [EnvironmentUsage], contract: Int = usageContractVersion) -> MergedUsage {
    var merged = MergedUsage()
    var current: [EnvironmentUsage] = []
    for environment in environments {
      let version = environment.summary.version
      if version >= usageMergeSince, version <= contract {
        current.append(environment)
      } else {
        merged.mismatches.append(
          ContractMismatch(environmentId: environment.id, label: environment.label, serverIsBehind: version < contract, version: version))
      }
    }
    let key = identity(current.flatMap { $0.summary.sources.map(\.fingerprint) })

    // Each folder goes to the newest complete reading of it.
    var owners: [String: SourceKey] = [:]
    var sessions: [String: Int] = [:]
    let ordered = current.indices.sorted {
      let left = current[$0], right = current[$1]
      return left.summary.readAt == right.summary.readAt ? left.id < right.id : left.summary.readAt > right.summary.readAt
    }
    for status in [Source.Status.ok, .partial, .failed] {
      for index in ordered {
        for (position, source) in current[index].summary.sources.enumerated() where source.status == status {
          let folder = key(source.fingerprint)
          if owners[folder] != nil {
            merged.duplicates.append("\(current[index].label): \(source.fingerprint.path)")
            continue
          }
          owners[folder] = SourceKey(environment: index, source: position)
          sessions[folder] = source.sessions
        }
      }
    }

    // Keep cells only a newer partial reading has; totals can't settle overlapping records.
    var seen: [String: Set<[String]>] = [:]
    var supplemental: [Int: Set<Int>] = [:]
    for index in ordered {
      let summary = current[index].summary
      for source in summary.sources where source.status == .partial {
        let folder = key(source.fingerprint)
        guard let owner = owners[folder] else { continue }
        let other = current[owner.environment].summary
        let owning = other.sources[owner.source]
        // A reading under another model filter counts different records, so its cells aren't missing ones.
        guard owning.status == .ok, summary.readAt > other.readAt, summary.modelFilter == other.modelFilter else { continue }
        var cells = seen[folder] ?? Set(buckets(of: owning, in: other).map { cell(other.buckets[$0]) })
        var added = false
        for position in buckets(of: source, in: summary) where cells.insert(cell(summary.buckets[position])).inserted {
          supplemental[index, default: []].insert(position)
          added = true
        }
        seen[folder] = cells
        if added { sessions[folder] = max(sessions[folder] ?? 0, source.sessions) }
      }
    }

    var providers = Ordered<Provider, ProviderTotals>()
    var models = Ordered<ModelKey, ModelTotals>()
    var days: [String: PeriodTotals] = [:]
    var hours: [String: PeriodTotals] = [:]
    var reported = 0
    var unpriced = 0

    for (index, environment) in current.enumerated() {
      let summary = environment.summary
      var providersOwned: Set<Provider> = []
      var foldersOwned: Set<String> = []
      var sessionsByProvider = Ordered<Provider, Int>()
      for (position, source) in summary.sources.enumerated() where source.status != .missing {
        let folder = key(source.fingerprint)
        // By source, not server: one server can reach a folder through two mounts.
        guard owners[folder] == SourceKey(environment: index, source: position) else { continue }
        let provider = source.fingerprint.provider
        providersOwned.insert(provider)
        foldersOwned.insert("\(provider.rawValue)\u{0}\(source.fingerprint.path)")
        sessionsByProvider[provider, default: 0] += sessions[folder] ?? source.sessions
      }
      let extra = supplemental[index] ?? []
      let owned = summary.buckets.enumerated().filter { position, bucket in
        if extra.contains(position) { return true }
        guard let path = bucket.sourcePath else { return providersOwned.contains(bucket.provider) }
        return foldersOwned.contains("\(bucket.provider.rawValue)\u{0}\(path)")
      }.map(\.element)
      if !owned.isEmpty { merged.contributing.append(environment.id) }

      for (provider, count) in sessionsByProvider.entries {
        merged.sessions += count
        if count == 0 { continue }
        providers[provider, default: ProviderTotals(provider: provider)].sessions += count
      }

      for bucket in owned {
        let tokens = bucket.totals.all
        merged.cost += bucket.cost
        merged.savings.add(bucket)
        merged.totals = merged.totals + bucket.totals
        merged.records += bucket.records
        unpriced += bucket.unpricedRecords
        if bucket.costSource == .providerReported { reported += bucket.records }
        if let category = bucket.category {
          merged.categoryCost.input += category.input
          merged.categoryCost.cacheRead += category.cacheRead
          merged.categoryCost.cacheWrite += category.cacheWrite
          merged.categoryCost.output += category.output
        }
        merged.fastCost += bucket.fast ?? 0
        merged.ultrafastCost += bucket.ultrafast ?? 0
        merged.speedPremium += bucket.premium ?? 0

        var provider = providers[bucket.provider] ?? ProviderTotals(provider: bucket.provider)
        provider.cost += bucket.cost
        provider.tokens += tokens
        provider.records += bucket.records
        providers[bucket.provider] = provider

        let id = ModelKey(provider: bucket.provider, model: bucket.model)
        var model = models[id] ?? ModelTotals(provider: bucket.provider, model: bucket.model)
        model.cost += bucket.cost
        model.totals = model.totals + bucket.totals
        model.records += bucket.records
        model.unpricedRecords += bucket.unpricedRecords
        model.savings.add(bucket)
        if let count = bucket.unpricedTokens {
          model.unpricedTokens += Double(count)
        } else if bucket.records > 0 {
          model.unpricedTokens += Double(tokens) * Double(bucket.unpricedRecords) / Double(bucket.records)
        }
        models[id] = model

        func add(to periods: inout [String: PeriodTotals], _ start: String) {
          var period = periods[start] ?? PeriodTotals(id: start, day: bucket.day)
          period.cost += bucket.cost
          period.tokens += tokens
          period.byProvider[bucket.provider, default: Spend()].cost += bucket.cost
          period.byProvider[bucket.provider, default: Spend()].tokens += tokens
          period.byModel[id, default: Spend()].cost += bucket.cost
          period.byModel[id, default: Spend()].tokens += tokens
          periods[start] = period
        }
        add(to: &days, bucket.day)
        if let hour = bucket.hourStart { add(to: &hours, hour) }
      }
    }

    let cost = merged.cost
    let tokens = merged.tokens
    merged.providers = providers.values.map {
      var total = $0
      total.costShare = cost == 0 ? 0 : total.cost / cost
      total.tokenShare = tokens == 0 ? 0 : Double(total.tokens) / Double(tokens)
      return total
    }.stableSorted { $0.cost > $1.cost }
    merged.models = models.values.map {
      var total = $0
      total.costShare = cost == 0 ? 0 : total.cost / cost
      total.tokenShare = tokens == 0 ? 0 : Double(total.tokens) / Double(tokens)
      return total
    }.stableSorted { $0.cost != $1.cost ? $0.cost > $1.cost : $0.tokens > $1.tokens }
    merged.daily = days.values.sorted { $0.id < $1.id }
    merged.hourly = hours.values.sorted { $0.id < $1.id }
    if merged.records > 0 {
      let records = Double(merged.records)
      merged.providerReportedShare = Double(reported) / records
      merged.unpricedShare = Double(unpriced) / records
      merged.modelPricedShare = Double(merged.records - reported - unpriced) / records
    }
    merged.unsplitCost = max(0, cost - merged.categoryCost.sum)
    merged.standardCost = max(0, cost - merged.fastCost - merged.ultrafastCost)
    return merged
  }
}

/// A dictionary that keeps the order its keys first came in, which decides ties as in T3.
private struct Ordered<Key: Hashable, Value> {
  private var keys: [Key] = []
  private var table: [Key: Value] = [:]

  subscript(key: Key) -> Value? {
    get { table[key] }
    set {
      if table[key] == nil, newValue != nil { keys.append(key) }
      table[key] = newValue
    }
  }

  subscript(key: Key, default value: Value) -> Value {
    get { table[key] ?? value }
    set { self[key] = newValue }
  }

  var values: [Value] { keys.compactMap { table[$0] } }
  var entries: [(Key, Value)] { keys.compactMap { key in table[key].map { (key, $0) } } }
}

extension Array {
  func stableSorted(by before: (Element, Element) -> Bool) -> [Element] {
    enumerated().sorted { before($0.element, $1.element) || (!before($1.element, $0.element) && $0.offset < $1.offset) }.map(\.element)
  }
}
