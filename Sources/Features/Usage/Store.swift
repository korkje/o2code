import Foundation
import O2Core
import Observation
import T3Kit

/// What one server says about its agents, followed while usage is on screen.
struct ServerFacts: Equatable {
  var settings: JSON = [:]
  var providers: [LimitProvider] = []
  var sources: [LimitSource] = []
  var capabilities: JSON = [:]
  var loaded = false

  /// A change to any of these means the history must be read again.
  var scanKey: String {
    let instances = settings["providerInstances"]?.object ?? [:]
    let access = instances.keys.sorted().map { "\($0):\(instances[$0]?["enabled"]?.bool ?? true):\(instances[$0]?["usageAccess"]?.string ?? "")" }
    let filters = ["usagePriceOverrides", "usageModelAliases", "usageModelFilter"].map { settings[$0]?.serialized() ?? "" }
    return (access + filters).joined(separator: "\n")
  }
}

/// One server's history for one period.
struct Reading {
  var summary: Summary?
  var error: String?
  var loading = false
  /// What was asked, so an unchanged answer is only reused for the same question.
  var input: [String: JSON] = [:]
}

struct ReadingKey: Hashable {
  var server: Server.ID
  var period: Period
}

@Observable final class UsageStore {
  static let shared = UsageStore()

  enum Sheet: Identifiable, Equatable {
    case model(ModelKey)
    case prices(adding: String?)

    var id: String { String(describing: self) }
  }

  var metric: Metric { didSet { save(metric.rawValue, "usage.metric") } }
  /// The period that was picked. Its history is read at once.
  var period: Period { didSet { save(period.rawValue, "usage.period") } }
  /// The period on the page. It follows `period` once there is something to show for it, so
  /// switching doesn't pass through a loading state that is gone before it can be read.
  private(set) var shown: Period
  var hidden: Set<Provider> { didSet { save(hidden.map(\.rawValue).sorted(), "usage.hidden") } }
  /// Nil means every server.
  var selected: Set<Server.ID>?
  var sheet: Sheet?

  /// A reset credit someone asked to use, until they confirm or cancel.
  struct PendingReset {
    var choice: ResetChoice
    var serverId: Server.ID
  }
  var pendingReset: PendingReset?
  private(set) var redeeming = false
  /// What came of the last one.
  var resetResult: String?

  private(set) var facts: [Server.ID: ServerFacts] = [:]
  private(set) var readings: [ReadingKey: Reading] = [:]
  /// Bumped to read everything again.
  private(set) var generation = 0

  /// Made-up limits and settings a studio run puts in place of a server's own.
  var madeUp: [Server.ID: (providers: [LimitProvider], sources: [LimitSource])] = [:]
  var cardOverride: Bool?
  /// Machines a studio run asks for a method they do not have, as a T3 older than the method would be.
  var madeOld: Set<Server.ID> = []
  /// Where a studio run scrolls the page to.
  var anchor: String?

  @ObservationIgnored private var following: [Server.ID: (connection: ObjectIdentifier, task: Task<Void, Never>)] = [:]
  @ObservationIgnored private var limitsAsked: [Server.ID: Date] = [:]
  @ObservationIgnored private var forced: Set<ReadingKey> = []

  private init() {
    let saved = UserDefaults.standard
    metric = saved.string(forKey: "usage.metric").flatMap(Metric.init(rawValue:)) ?? .limits
    let picked = Period(rawValue: saved.integer(forKey: "usage.period")) ?? .month
    period = picked
    shown = picked
    hidden = Set((saved.stringArray(forKey: "usage.hidden") ?? []).compactMap(Provider.init(rawValue:)))
  }

  /// A studio run must not change what the person chose.
  private func save(_ value: Any, _ key: String) {
    if !AppModel.isStudio { UserDefaults.standard.set(value, forKey: key) }
  }

  // MARK: Following a server

  /// Keeps one subscription per connection, with the limit sources the app's own does not ask for.
  func follow(_ server: Server) {
    guard let connection = server.connection else { return }
    let key = ObjectIdentifier(connection)
    if following[server.id]?.connection == key { return }
    following[server.id]?.task.cancel()
    let id = server.id
    let task = Task { [weak self] in
      do {
        try await connection.stream("subscribeServerConfig", ["usageLimitSources": true]) { events in
          for event in events { self?.apply(event, to: id) }
        }
      } catch {}
      if self?.following[id]?.connection == key { self?.following[id] = nil }
    }
    following[server.id] = (key, task)
  }

  private func apply(_ event: JSON, to id: Server.ID) {
    var fact = facts[id] ?? ServerFacts()
    func providers(_ json: JSON) -> [LimitProvider] { (json.array ?? []).compactMap(LimitProvider.init) }
    func sources(_ json: JSON) -> [LimitSource] { (json.array ?? []).compactMap(LimitSource.init) }
    if let config = event["config"] {
      fact.providers = providers(config["providers"] ?? [])
      fact.sources = sources(config["usageLimitSources"] ?? [])
      fact.settings = config["settings"] ?? [:]
      fact.capabilities = config["environment"]?["capabilities"] ?? [:]
      fact.loaded = true
    } else if let payload = event["payload"] {
      if let list = payload["providers"] { fact.providers = providers(list) }
      if event["type"]?.string == "usageLimitSourcesUpdated", let list = payload["sources"] { fact.sources = sources(list) }
      if event["type"]?.string == "settingsPatched" {
        fact.settings = fact.settings.patched(set: payload["set"], reset: payload["reset"])
      } else if let settings = payload["settings"] {
        fact.settings = settings
      }
    }
    if facts[id] != fact { facts[id] = fact }
  }

  // MARK: Choosing

  func servers(in model: AppModel) -> [Server] {
    model.servers.filter { selected?.contains($0.id) ?? true }
  }

  func limitEnvironments(_ servers: [Server]) -> [LimitEnvironment] {
    servers.compactMap { server in
      let fact = facts[server.id]
      let fake = madeUp[server.id]
      // What an offline server said last is not what is left now.
      guard server.status == .online, fact != nil || fake != nil else { return nil }
      return LimitEnvironment(
        id: server.id, label: server.name, providers: fake?.providers ?? fact?.providers ?? [],
        sources: fake?.sources ?? fact?.sources ?? [])
    }
  }

  func reading(_ server: Server) -> Reading? { readings[ReadingKey(server: server.id, period: shown)] }

  /// True when every machine has answered, one way or the other, for the picked period.
  func isReady(_ servers: [Server]) -> Bool {
    servers.allSatisfy { server in
      guard server.status == .online else { return true }
      let reading = readings[ReadingKey(server: server.id, period: period)]
      return reading?.summary != nil || reading?.error != nil
    }
  }

  func isReading(_ servers: [Server]) -> Bool {
    servers.contains { $0.status == .online && readings[ReadingKey(server: $0.id, period: period)]?.loading == true }
  }

  func show() { shown = period }

  /// The answers of the chosen servers, without the hidden providers.
  func usage(_ servers: [Server]) -> [EnvironmentUsage] {
    servers.compactMap { server in
      guard server.status == .online, var summary = reading(server)?.summary else { return nil }
      if !hidden.isEmpty {
        summary.buckets.removeAll { hidden.contains($0.provider) }
        summary.sources.removeAll { hidden.contains($0.fingerprint.provider) }
      }
      return EnvironmentUsage(id: server.id, label: server.name, summary: summary)
    }
  }

  func accessPrompts(_ servers: [Server]) -> [AccessPrompt] {
    servers.filter { $0.status == .online }.flatMap { server -> [AccessPrompt] in
      let fact = facts[server.id]
      let requests = reading(server)?.summary?.accessRequests ?? []
      return Access.unanswered(
        requests, settings: fact?.loaded == true ? fact?.settings : nil, providers: fact?.loaded == true ? fact?.providers : nil
      ).map { AccessPrompt(serverId: server.id, serverName: server.name, instanceId: $0.instanceId, driver: $0.driver) }
    }
  }

  // MARK: Reading history

  func load(_ server: Server) async {
    guard server.status == .online, let connection = server.connection else { return }
    let key = ReadingKey(server: server.id, period: period)
    let force = forced.remove(key) != nil
    var input = Window(key.period).input
    if let filter = facts[server.id]?.settings["usageModelFilter"] { input["modelFilter"] = filter }
    var reading = readings[key] ?? Reading()
    var base = reading.input == input ? reading.summary : nil
    reading.loading = true
    reading.error = nil
    readings[key] = reading

    func ask(_ extra: [String: JSON]) async throws -> Summary {
      var payload = input.merging(extra) { $1 }
      if let revision = base?.revision { payload["ifRevision"] = .string(revision) }
      let answer = try await connection.call(madeOld.contains(server.id) ? "server.getUsageSummary.missing" : "server.getUsageSummary", .object(payload))
      guard let summary = Summary(answer) else { throw ConnectionError.rejected(["message": "T3 sent usage this app cannot read."]) }
      return summary.hydrated(from: base)
    }
    func keep(_ summary: Summary) {
      readings[key]?.summary = summary
      readings[key]?.input = input
      base = summary
    }
    let stale: [String: JSON] = force ? [:] : ["maxStaleMs": 60_000]

    do {
      // A first look answers from what the server has already read.
      if base == nil, !force, let first = try? await ask(["provisional": true]) {
        keep(first)
        if !first.sources.contains(where: \.refreshing) {
          readings[key]?.loading = false
          return
        }
      }
      var summary = try await ask(stale.merging(force ? ["awaitRefresh": true] : [:]) { $1 })
      keep(summary)
      if summary.sources.contains(where: \.refreshing) {
        summary = (try? await ask(stale.merging(["awaitRefresh": true]) { $1 })) ?? summary
        keep(summary)
      }
    } catch {
      if !Task.isCancelled { readings[key]?.error = Self.describe(error) }
    }
    readings[key]?.loading = false
  }

  static func describe(_ error: Error) -> String {
    if case ConnectionError.rejected(let cause) = error {
      let text = cause.serialized()
      if text.contains("Unknown request tag") { return "This server needs an update to show usage." }
      if text.contains("requiredScope") { return "This connection does not have access to diagnostics and usage." }
    }
    return error.localizedDescription
  }

  // MARK: Refreshing

  /// Reads prices and history afresh, and limits from the agents themselves.
  func refresh(_ servers: [Server]) async {
    for server in servers { forced.insert(ReadingKey(server: server.id, period: period)) }
    for server in servers where server.status == .online {
      if metric == .limits {
        await refreshLimits(server, fresh: true)
      } else {
        _ = try? await server.connection?.call("server.refreshUsageRates", [:])
      }
    }
    generation += 1
  }

  /// Showing limits asks for new ones, at most every five minutes by itself.
  func refreshLimits(_ server: Server, fresh: Bool) async {
    guard server.status == .online, let connection = server.connection else { return }
    if !fresh, let asked = limitsAsked[server.id], Date.now.timeIntervalSince(asked) < 300 { return }
    limitsAsked[server.id] = .now
    _ = try? await connection.call("server.refreshProviders", ["limitsOnly": true, "fresh": .bool(fresh)])
  }

  // MARK: Changing

  /// Records an answer for every agent asked about. Returns what went wrong, or nil.
  func answer(_ prompts: [AccessPrompt], allowed: Set<String>, model: AppModel) async -> String? {
    var failure: String?
    for prompt in prompts {
      guard let server = model.server(prompt.serverId), let connection = server.connection, let fact = facts[prompt.serverId], fact.loaded
      else {
        failure = "Could not save usage access"
        continue
      }
      do {
        // A save rewrites the agent from its saved settings, so it uses the latest.
        _ = try await connection.call(
          "server.updateSettings", Access.answer(prompt, settings: facts[prompt.serverId]?.settings ?? fact.settings, allow: allowed.contains(prompt.id)))
      } catch {
        failure = "Could not save usage access: \(Self.describe(error))"
      }
    }
    for prompt in prompts { forced.insert(ReadingKey(server: prompt.serverId, period: period)) }
    generation += 1
    return failure
  }

  /// Sends one server's price changes. Returns what went wrong, or nil.
  func savePrices(_ patch: JSON, to server: Server) async -> String? {
    guard server.status == .online, let connection = server.connection else { return "Offline" }
    do {
      _ = try await connection.call("server.updateSettings", ["patch": patch])
      return nil
    } catch {
      return "Could not save. \(Self.describe(error))"
    }
  }

  /// Spends a reset credit on the account, so it is only called from a confirmation.
  func redeem(_ target: RedeemTarget, on server: Server) async {
    guard !redeeming else { return }
    guard server.status == .online, let connection = server.connection else {
      resetResult = "\(server.name) is offline. Nothing was sent."
      return
    }
    redeeming = true
    defer { redeeming = false }
    do {
      let answer = try await connection.call("provider.consumeResetCredit", target.json)
      let outcome = LimitRules.outcome(answer["outcome"]?.string)
      await refreshLimits(server, fresh: true)
      resetResult = answer["warning"]?.string.map { "\(outcome) \($0)" } ?? outcome
    } catch {
      resetResult = "\(LimitRules.outcome(nil)) \(Self.describe(error))"
    }
  }

  // MARK: The details card's setting

  /// T3 keeps which rows the details card shows on each computer, in its app's own settings.
  static func cardSetting(_ settings: JSON) -> Bool {
    let settings = settings["settings"] ?? settings
    if let chosen = UserDefaults.standard.object(forKey: "usage.inDetails") as? Bool { return chosen }
    return settings["threadDetailsItems"]?["usage"]?.bool ?? settings["threadDetailsUsageEnabled"]?.bool ?? false
  }

  static var cardSettingFile: URL {
    let home = ProcessInfo.processInfo.environment["O2_T3_HOME"].map { URL(filePath: $0) }
      ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".t3")
    return home.appending(path: "userdata/client-settings.json")
  }

  var showsCard: Bool {
    cardOverride
      ?? (try? Data(contentsOf: Self.cardSettingFile)).flatMap { try? JSON.parse($0) }.map(Self.cardSetting)
      ?? false
  }
}
