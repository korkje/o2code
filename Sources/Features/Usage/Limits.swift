import Foundation

// T3's `usageLimits`: the same account counted once across machines, pooled per provider, with the
// pace of each window and what its resets give back.

struct LimitAccount: Equatable, Identifiable {
  struct Place: Equatable {
    var id: String
    var label: String
  }

  struct Redeem: Equatable {
    var environmentId: String
    var target: RedeemTarget
  }

  var key: String
  var driver: String
  var displayName: String?
  var email: String?
  var plan: String?
  /// The servers signed in to this account. Empty when only a hub knows it.
  var places: [Place]
  var sourceLabel: String?
  var redeem: Redeem?
  var limits: Limits

  var id: String { key }
}

struct PoolMember: Equatable {
  var account: LimitAccount
  var window: LimitWindow
  /// What its reset gives back, which differs from what is used when a week is spent.
  var refill: Double
}

enum Pace: Equatable {
  case ahead, on, under

  var text: String {
    switch self {
    case .ahead: "Ahead of pace: spending faster than the window elapses"
    case .on: "On pace with the window"
    case .under: "Under pace: headroom left for the rest of the window"
    }
  }

  var short: String {
    switch self {
    case .ahead: "Ahead of pace"
    case .on: "On pace"
    case .under: "Under pace"
    }
  }

  var symbol: String {
    switch self {
    case .ahead: "hare"
    case .on: "equal"
    case .under: "tortoise"
    }
  }

  init(used: Double, elapsed: Double) {
    let gap = used - elapsed * 100
    self = gap > 5 ? .ahead : gap < -5 ? .under : .on
  }
}

struct PoolWindow: Equatable, Identifiable {
  struct Column: Equatable, Identifiable {
    var account: LimitAccount
    /// Nil when this account has no such window.
    var member: PoolMember?
    var id: String { account.key }
  }

  struct Reset: Equatable {
    var member: PoolMember
    var at: Date
    var restores: Int
  }

  var id: String
  var kind: LimitWindow.Kind
  var label: String
  var members: [PoolMember]
  var columns: [Column]
  var remaining: Int
  var used: Int
  var pace: Pace?
  var paceRemaining: Int?
  var resets: [Reset]
}

struct LimitPool: Equatable, Identifiable {
  var driver: String
  var accounts: [LimitAccount]
  var windows: [PoolWindow]
  var id: String { driver }
}

struct ExternalLink: Equatable, Identifiable {
  var driver: String
  var label: String
  var url: String
  var message: String?
  var accounts: [String]
  var id: String { "\(driver) \(url)" }
}

struct ResetChoice: Equatable, Identifiable {
  var id: String
  var summary: String
  var action: String
  var confirmation: String
  var count: Int
  var target: RedeemTarget
}

/// What the thread's provider has left, gathered for its details card.
struct ThreadLimits {
  struct Account {
    var id: String
    var driver: String
    var label: String
    var limits: Limits
  }

  var accounts: [Account]
  var notices: [String]
}

enum LimitRules {
  static let displayNames = [
    "antigravity": "Antigravity", "codex": "Codex", "claudeAgent": "Claude", "cursor": "Grok Build",
    "githubCopilot": "GitHub Copilot", "grok": "Grok Build (legacy ACP)", "fx": "fx", "kiro": "Kiro", "muse": "Muse Code",
    "acpRegistry": "ACP Registry", "pi": "Pi", "opencode": "OpenCode",
  ]

  static func name(of driver: String) -> String { displayNames[driver] ?? driver }

  /// Codex plans spend credits only after their windows, so an empty balance is not a limit there.
  static func planWindows(_ driver: String, _ windows: [LimitWindow]) -> [LimitWindow] {
    driver == "codex" && windows.contains { $0.id == "primary" || $0.id == "secondary" }
      ? windows.filter { $0.id != "individual" } : windows
  }

  private static func providersWithLimits(_ providers: [LimitProvider]) -> [LimitProvider] {
    providers.filter { $0.enabled && $0.installed && $0.available && $0.limits != nil }
  }

  static func notice(_ limits: Limits) -> String? {
    if limits.needsUsageAccess { return "Allow usage access to show this agent's limits." }
    switch limits.unavailable {
    case .unsupported: return limits.message ?? "This account has no subscription limits."
    case .probeFailed: return limits.message ?? "Could not read limits."
    case nil: return limits.windows.isEmpty ? "No limits reported." : nil
    }
  }

  // MARK: Who an account is

  private struct Report {
    var driver: String
    var email: String?
    var workspaceId: String?
    var limits: Limits?

    init(_ provider: LimitProvider) {
      (driver, email, workspaceId, limits) = (provider.driver, provider.email, provider.workspaceId, provider.limits)
    }

    init(_ account: HubAccount) {
      (driver, email, workspaceId, limits) = (account.driver, account.email, account.workspaceId, account.limits)
    }

    var key: String? {
      if let email = email?.trimmingCharacters(in: .whitespaces).lowercased(), !email.isEmpty { return "\(driver):\(email)" }
      return limits?.fingerprint.map { "\(driver):credential:\($0)" }
    }
  }

  private struct Resolver {
    private var workspaces: [String: [String]] = [:]

    /// Every enabled login counts, even one whose workspace could not be read.
    init(_ reports: [Report]) {
      for report in reports {
        guard let key = report.key, let workspace = report.workspaceId else { continue }
        if workspaces[key]?.contains(workspace) != true { workspaces[key, default: []].append(workspace) }
      }
    }

    init(_ environments: [LimitEnvironment]) {
      self.init(
        environments.flatMap { $0.providers.filter(\.enabled).map(Report.init) + $0.sources.flatMap { $0.accounts.map(Report.init) } })
    }

    func resolve(_ report: Report) -> String? {
      guard let key = report.key else { return nil }
      if let workspace = report.workspaceId { return "\(key):\(workspace)" }
      guard let known = workspaces[key] else { return key }
      return known.count == 1 ? "\(key):\(known[0])" : nil
    }
  }

  private static func hubAccountName(_ account: HubAccount) -> String {
    account.id.lowercased().hasSuffix(".json") ? String(account.id.dropLast(5)) : account.id
  }

  /// Source ids belong to one server, so only a remote address names the same hub on two of them.
  static func hubIdentity(_ environmentId: String, _ source: LimitSource) -> String {
    let pattern = /^https?:\/\/(\[[0-9a-fA-F:.]+\]|[^:\/?#@]+)(?::\d+)?(?:\/|$)/
    guard let endpoint = source.endpoint, let host = endpoint.prefixMatch(of: pattern).map({ String($0.1) }), !isThisMachine(host)
    else { return "\(environmentId):\(source.id)" }
    return endpoint
  }

  private static func isThisMachine(_ host: String) -> Bool {
    var name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    while name.hasSuffix(".") { name.removeLast() }
    let parts = name.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
    let loopback = name == "localhost" || name == "::1" || (parts.count == 4 && parts.allSatisfy { $0 != nil } && parts[0] == 127)
    let wildcard = ["0.0.0.0", "::", "[::]"].contains(host)
    return loopback || wildcard || host.contains(/(?i)\.localhost\.*$|^\[::ffff:(?:127\.|7f[0-9a-f]{2}:)/)
  }

  private static func rowKey(_ resolver: Resolver, _ environmentId: String, _ provider: LimitProvider) -> String {
    resolver.resolve(Report(provider)) ?? "\(environmentId):\(provider.instanceId)"
  }

  private static func rowKey(_ resolver: Resolver, _ environmentId: String, _ source: LimitSource, _ account: HubAccount) -> String {
    resolver.resolve(Report(account))
      ?? "\(hubIdentity(environmentId, source)):\(account.id)\(account.workspaceId.map { ":\($0)" } ?? "")"
  }

  // MARK: Accounts

  static func accounts(_ environments: [LimitEnvironment]) -> [LimitAccount] {
    var order: [String] = []
    var accounts: [String: LimitAccount] = [:]
    var creditSources: [String: LimitAccount] = [:]
    var hubRedeems: [String: LimitAccount] = [:]
    var planSources: [String: LimitAccount] = [:]

    func fresher(_ next: LimitAccount, than previous: LimitAccount?) -> Bool {
      previous.map { next.limits.checkedAt > $0.limits.checkedAt } ?? true
    }

    func merge(_ key: String, _ next: LimitAccount) {
      // A hub's redemption also clears its routing cooldown; the balance still follows the freshest read.
      if case .hub = next.redeem?.target, fresher(next, than: hubRedeems[key]) { hubRedeems[key] = next }
      if next.limits.resetCredits != nil, fresher(next, than: creditSources[key]) { creditSources[key] = next }
      if next.plan?.isEmpty == false, fresher(next, than: planSources[key]) { planSources[key] = next }
      guard let previous = accounts[key] else {
        order.append(key)
        accounts[key] = next
        return
      }
      let places = previous.places + next.places.filter { place in !previous.places.contains { $0.id == place.id } }
      let winner = fresher(next, than: previous) ? next : previous
      let credit = creditSources[key]
      // A hub's e-mail names the account better than the driver's default agent name.
      let hubEmail = [previous, next].contains { $0.places.isEmpty && $0.email != nil }
      func isDriverName(_ name: String?) -> Bool {
        name?.lowercased() != nil && name?.lowercased() == displayNames[previous.driver]?.lowercased()
      }
      let named =
        [previous, next].first { $0.displayName != nil && !isDriverName($0.displayName) }?.displayName
        ?? (previous.displayName == nil ? next : previous).displayName
      var merged = previous
      merged.displayName = hubEmail && isDriverName(named) ? nil : named
      merged.plan = planSources[key]?.plan ?? previous.plan ?? next.plan
      merged.places = places
      merged.sourceLabel = places.isEmpty ? previous.sourceLabel ?? next.sourceLabel : nil
      merged.redeem = hubRedeems[key]?.redeem ?? (credit.map(\.redeem) ?? winner.redeem ?? previous.redeem ?? next.redeem)
      merged.limits = winner.limits
      merged.limits.resetCredits = credit?.limits.resetCredits
      accounts[key] = merged
    }

    let resolver = Resolver(environments)
    for environment in environments {
      for provider in providersWithLimits(environment.providers) {
        guard let limits = provider.limits, notice(limits) == nil else { continue }
        let name = provider.displayName?.trimmingCharacters(in: .whitespaces)
        merge(
          rowKey(resolver, environment.id, provider),
          LimitAccount(
            key: "\(environment.id):\(provider.instanceId)", driver: provider.driver,
            displayName: name?.isEmpty == false ? name : nil, email: provider.email, plan: provider.plan,
            places: [LimitAccount.Place(id: environment.id, label: environment.label)], sourceLabel: nil,
            redeem: LimitAccount.Redeem(environmentId: environment.id, target: .instance(provider.instanceId, creditId: nil)),
            limits: limits))
      }
    }
    for environment in environments {
      for source in environment.sources {
        let label = environments.count > 1 ? "\(environment.label) · \(source.label)" : source.label
        for account in source.accounts where notice(account.limits) == nil {
          // A resolved account has an identity already; its public key must stay apart from others'.
          let hub = resolver.resolve(Report(account)) != nil ? "\(environment.id):\(source.id)" : hubIdentity(environment.id, source)
          merge(
            rowKey(resolver, environment.id, source, account),
            LimitAccount(
              key: "\(hub):\(account.id)\(account.workspaceId.map { ":\($0)" } ?? "")", driver: account.driver,
              displayName: account.email != nil ? nil : hubAccountName(account), email: account.email, plan: account.plan,
              places: [], sourceLabel: label,
              redeem: account.limits.resetCredits?.nextCreditId.map {
                LimitAccount.Redeem(environmentId: environment.id, target: .hub(sourceId: source.id, accountId: account.id, creditId: $0))
              },
              limits: account.limits))
        }
      }
    }
    return order.compactMap { accounts[$0] }
  }

  /// Hub accounts whose read failed and that nothing else shows a row for, with their names.
  static func unshownFailedHubAccounts(_ environments: [LimitEnvironment]) -> [(source: String, account: String, name: String, limits: Limits)] {
    let resolver = Resolver(environments)
    var shown: Set<String> = []
    for environment in environments {
      for provider in providersWithLimits(environment.providers) where provider.limits.map({ notice($0) == nil }) == true {
        shown.insert(rowKey(resolver, environment.id, provider))
      }
      for source in environment.sources {
        for account in source.accounts where notice(account.limits) == nil {
          shown.insert(rowKey(resolver, environment.id, source, account))
        }
      }
    }
    var failed: [(String, String, String, Limits)] = []
    for environment in environments {
      for source in environment.sources {
        for account in source.accounts where account.limits.unavailable == .probeFailed {
          if !shown.insert(rowKey(resolver, environment.id, source, account)).inserted { continue }
          failed.append(("\(environment.id):\(source.id)", account.id, account.email ?? hubAccountName(account), account.limits))
        }
      }
    }
    return failed
  }

  // MARK: Pools

  private static let kindOrder: [LimitWindow.Kind] = [.session, .weekly, .monthly, .other]

  private static func antigravityGroup(_ window: LimitWindow) -> (rank: Int, key: String) {
    // Older servers separate the family with a dot. The first family now leaves its name out.
    let label = window.label.trimmingCharacters(in: .whitespaces).lowercased()
    let labelGroup = label.wholeMatch(of: /(.+?)(?: · .+| session| weekly)/).map { String($0.1).trimmingCharacters(in: .whitespaces) }
    let prefix = window.id.wholeMatch(of: /(.+)-[^-]+/).map { String($0.1).lowercased() }
    let key = prefix ?? (labelGroup != "antigravity" ? labelGroup : nil) ?? window.id.lowercased()
    if prefix == "gemini" || prefix?.hasPrefix("gemini-") == true || label == "session" || label == "weekly"
      || label.hasPrefix("gemini ") || labelGroup?.hasPrefix("gemini") == true
    {
      return (0, prefix ?? "gemini")
    }
    if prefix == "3p" || prefix?.hasPrefix("3p-") == true || label.hasPrefix("claude and gpt ")
      || labelGroup?.contains("claude") == true || labelGroup?.contains("gpt") == true
    {
      return (1, prefix ?? "3p")
    }
    return (2, key)
  }

  private static func order(_ driver: String, _ left: LimitWindow, _ right: LimitWindow) -> Int {
    let kinds = kindOrder.firstIndex(of: left.kind)! - kindOrder.firstIndex(of: right.kind)!
    guard driver == "antigravity" else { return kinds }
    let a = antigravityGroup(left), b = antigravityGroup(right)
    if a.rank != b.rank { return a.rank - b.rank }
    if a.key != b.key { return a.key < b.key ? -1 : 1 }
    if kinds != 0 { return kinds }
    return left.id == right.id ? 0 : left.id < right.id ? -1 : 1
  }

  static func sorted(_ driver: String, _ windows: [LimitWindow]) -> [LimitWindow] {
    driver == "antigravity" ? windows.stableSorted { order(driver, $0, $1) < 0 } : windows
  }

  private static func capacity(_ account: LimitAccount, _ kind: LimitWindow.Kind) -> Double? {
    guard let plan = account.plan else { return nil }
    if account.driver == "codex", kind == .session || kind == .weekly {
      return ["ChatGPT Plus Subscription": 1.0, "ChatGPT Pro 100 Subscription": 5, "ChatGPT Pro 200 Subscription": 20][plan]
    }
    // Claude's published plan multipliers describe the session allowance only.
    if account.driver == "claudeAgent", kind == .session { return ["Pro": 1.0, "Max": 5, "Ultra": 20][plan] }
    return nil
  }

  private static func poolKey(_ driver: String, _ window: LimitWindow) -> String {
    driver == "codex" && window.id != "individual" ? window.kind.rawValue : "\(window.kind.rawValue):\(window.id)"
  }

  /// A spent week blocks the session too, until whichever of the two resets later.
  private static func member(_ account: LimitAccount, _ reported: LimitWindow, now: Date) -> PoolMember {
    let spent =
      reported.kind == .session
      ? account.limits.windows.first {
        $0.usedPercent >= 100 && (account.driver == "claudeAgent" ? $0.id == "seven_day" : account.driver == "codex" && $0.kind == .weekly)
      } : nil
    guard let spent else { return PoolMember(account: account, window: reported, refill: reported.usedPercent) }
    let cutoff = max(now, account.limits.checkedAt)
    var resetsAt: Date?
    var refill = 0.0
    // A stale or missing clock cannot say when blocked quota becomes usable.
    if let week = spent.resetsAt, let session = reported.resetsAt, week > cutoff, session > cutoff {
      if session <= week {
        (resetsAt, refill) = (week, 100)
      } else if reported.usedPercent >= 100 {
        (resetsAt, refill) = (session, 100)
      } else {
        (resetsAt, refill) = (week, 100 - max(0, min(100, reported.usedPercent)))
      }
    }
    var window = reported
    window.usedPercent = 100
    window.resetsAt = resetsAt
    // Being blocked is not spending, so there is no pace clock.
    window.durationMinutes = nil
    return PoolMember(account: account, window: window, refill: refill)
  }

  /// Neumaier's compensated summation, so reset order cannot change a rounded result.
  private static func sum(_ values: [Double]) -> Double {
    var sum = 0.0
    var correction = 0.0
    for value in values {
      let next = sum + value
      correction += abs(sum) >= abs(value) ? sum - next + value : value - next + sum
      sum = next
    }
    return sum + correction
  }

  static func elapsedShare(_ window: LimitWindow, now: Date) -> Double? {
    guard let resets = window.resetsAt, let minutes = window.durationMinutes, minutes > 0 else { return nil }
    let length = Double(minutes) * 60
    return max(0, min(1, (length - resets.timeIntervalSince(now)) / length))
  }

  static func pace(_ window: LimitWindow, now: Date) -> Pace? {
    elapsedShare(window, now: now).map { Pace(used: window.usedPercent, elapsed: $0) }
  }

  static func paceRemaining(_ window: LimitWindow, now: Date) -> Int? {
    elapsedShare(window, now: now).map { Int(((1 - $0) * 100).rounded()) }
  }

  static let chatGptUsage = URL(string: "https://chatgpt.com/#settings/Usage")!

  static func shown(_ remaining: Int, used: Bool) -> Int { used ? 100 - remaining : remaining }
  static func amount(_ remaining: Int, used: Bool) -> String { "\(shown(remaining, used: used))% \(used ? "used" : "left")" }

  static func sharesChatGpt(_ environments: [LimitEnvironment]) -> Bool {
    environments.contains { $0.providers.contains(where: \.sharesChatGpt) }
  }

  /// What tells the accounts of one agent apart, by key: the name someone gave it, its address, or the
  /// machines signed in to it. An account that is alone is called what its agent is.
  static func names(_ accounts: [LimitAccount]) -> [String: String] {
    func isAlone(_ account: LimitAccount, _ value: (LimitAccount) -> String?) -> Bool {
      let own = value(account)?.lowercased()
      return accounts.filter { value($0)?.lowercased() == own }.count == 1
    }
    func machines(_ account: LimitAccount) -> String? {
      account.places.isEmpty ? account.sourceLabel : account.places.map(\.label).joined(separator: ", ")
    }
    let pairs = accounts.map { account in
      let agent = name(of: account.driver)
      guard accounts.count > 1 else { return [account.key: account.displayName ?? agent] }
      if let name = account.displayName, name.lowercased() != agent.lowercased(), isAlone(account, \.displayName) { return [account.key: name] }
      if let email = account.email, !email.isEmpty { return [account.key: email] }
      if let places = machines(account), isAlone(account, machines) { return [account.key: places] }
      return [account.key: account.displayName ?? agent]
    }
    return pairs.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
  }

  static func remaining(_ window: LimitWindow) -> Int { Int((100 - max(0, min(100, window.usedPercent))).rounded()) }

  private static func windows(_ accounts: [LimitAccount], now: Date) -> [PoolWindow] {
    var keys: [String] = []
    var byKey: [String: [PoolMember]] = [:]
    for account in accounts {
      for reported in account.limits.windows {
        let member = member(account, reported, now: now)
        let pooled = poolKey(account.driver, member.window)
        let key =
          byKey[pooled]?.contains { $0.account.key == account.key } == true
          ? "\(member.window.kind.rawValue):\(member.window.id)" : pooled
        if byKey[key] == nil { keys.append(key) }
        byKey[key, default: []].append(member)
      }
    }
    let pools = keys.map { key -> PoolWindow in
      let members = byKey[key]!
      let first = members[0].window
      // One unknown plan makes plans incomparable, so then every member counts once.
      let known = members.compactMap { capacity($0.account, first.kind) }
      let weights = known.count == members.count ? known : members.map { _ in 1.0 }
      let total = weights.reduce(0, +)
      let used = sum(zip(members, weights).map { $0.window.usedPercent * $1 }.sorted()) / total
      // Pace is judged only for windows with a reset clock.
      let timed = zip(members, weights).compactMap { member, weight in
        elapsedShare(member.window, now: now).map { (used: member.window.usedPercent, elapsed: $0, weight: weight) }
      }
      let timedWeight = timed.reduce(0) { $0 + $1.weight }
      let timedUsed = timed.reduce(0) { $0 + $1.used * $1.weight } / timedWeight
      let elapsed = timed.isEmpty ? nil : timed.reduce(0) { $0 + $1.elapsed * $1.weight } / timedWeight
      let resets = zip(members, weights).compactMap { member, weight in
        member.window.resetsAt.map { PoolWindow.Reset(member: member, at: $0, restores: Int((member.refill * weight / total).rounded())) }
      }.stableSorted { $0.at < $1.at }
      let clamped = max(0, min(100, used))
      return PoolWindow(
        id: members[0].account.driver == "codex" ? key : first.id, kind: first.kind, label: first.label, members: members,
        columns: accounts.map { account in PoolWindow.Column(account: account, member: members.first { $0.account.key == account.key }) },
        remaining: Int((100 - clamped).rounded()), used: Int(clamped.rounded()),
        pace: elapsed.map { Pace(used: timedUsed, elapsed: $0) },
        paceRemaining: elapsed.map { Int(((1 - $0) * 100).rounded()) }, resets: resets)
    }
    let driver = accounts.first?.driver ?? ""
    return pools.stableSorted { order(driver, $0.members[0].window, $1.members[0].window) < 0 }
  }

  static func pools(_ accounts: [LimitAccount], now: Date) -> [LimitPool] {
    var drivers: [String] = []
    var byDriver: [String: [LimitAccount]] = [:]
    for account in accounts {
      if byDriver[account.driver] == nil { drivers.append(account.driver) }
      byDriver[account.driver, default: []].append(account)
    }
    return drivers.map { driver in
      let members = byDriver[driver]!
      let first = members.flatMap(\.limits.windows).stableSorted { order(driver, $0, $1) < 0 }.first
      var resets: [String: Date] = [:]
      for account in members {
        guard let first, let window = account.limits.windows.first(where: { poolKey(driver, $0) == poolKey(driver, first) })
        else { continue }
        resets[account.key] = member(account, window, now: now).window.resetsAt
      }
      let sorted = members.sorted {
        let a = resets[$0.key] ?? .distantFuture, b = resets[$1.key] ?? .distantFuture
        if a != b { return a < b }
        let left = ($0.displayName ?? $0.email ?? $0.key).lowercased(), right = ($1.displayName ?? $1.email ?? $1.key).lowercased()
        return left == right ? $0.key < $1.key : left < right
      }
      return LimitPool(driver: driver, accounts: sorted, windows: windows(sorted, now: now))
    }
  }

  // MARK: Cursor's allowances

  private static let cursorWindows = [
    (id: "totalPercentUsed", label: "Overall", detail: "All usage on your plan this billing cycle."),
    (id: "autoPercentUsed", label: "Cursor Models", detail: "Grok, Composer, and Auto use this allowance."),
    (id: "apiPercentUsed", label: "Other Models", detail: "Usage allowance for third-party models such as Claude, GPT, and Gemini."),
  ]

  private static func hasDuplicateCursorTotal(_ pool: LimitPool) -> Bool {
    guard pool.windows.count == 2, let total = pool.windows.first(where: { $0.id == "totalPercentUsed" }),
      let auto = pool.windows.first(where: { $0.id == "autoPercentUsed" }), total.members.count == auto.members.count
    else { return false }
    return total.members.allSatisfy { member in
      member.account.limits.windows.contains {
        $0.id == auto.id && $0.kind == auto.kind && $0.usedPercent == member.window.usedPercent && $0.resetsAt == member.window.resetsAt
      }
    }
  }

  static func shownWindows(_ pool: LimitPool) -> [PoolWindow] {
    guard pool.driver == "cursor" else { return pool.windows }
    let ids = Set(pool.windows.map(\.id))
    let hideTotal = (ids.contains("autoPercentUsed") && ids.contains("apiPercentUsed")) || hasDuplicateCursorTotal(pool)
    func rank(_ id: String) -> Int { cursorWindows.firstIndex { $0.id == id } ?? cursorWindows.count }
    return pool.windows.filter { !hideTotal || $0.id != "totalPercentUsed" }.stableSorted { rank($0.id) < rank($1.id) }
  }

  /// The name of a window, and what it covers where that needs saying.
  static func title(of window: PoolWindow, in pool: LimitPool) -> (label: String, detail: String?) {
    guard pool.driver == "cursor", let details = cursorWindows.first(where: { $0.id == window.id }) else { return (window.label, nil) }
    let alone = (pool.windows.count == 1 && window.id == "totalPercentUsed") || hasDuplicateCursorTotal(pool)
    return alone ? (window.label, nil) : (details.label, details.detail)
  }

  // MARK: Notices and links

  static func notices(_ environments: [LimitEnvironment]) -> [String] {
    var notices: [String] = []
    func add(_ text: String) { if !notices.contains(text) { notices.append(text) } }
    func label(_ environment: LimitEnvironment, _ subject: String) -> String {
      environments.count > 1 ? "\(environment.label) · \(subject)" : subject
    }
    var failed = unshownFailedHubAccounts(environments)
    for environment in environments {
      for provider in providersWithLimits(environment.providers) {
        guard let limits = provider.limits else { continue }
        // A bare "unsupported" means there are no limits; a usage link shows its own message.
        if limits.unavailable == .unsupported, limits.message == nil || (limits.externalUsage != nil && !provider.signedOut) { continue }
        let name = provider.displayName?.trimmingCharacters(in: .whitespaces)
        if let notice = notice(limits) { add("\(label(environment, name?.isEmpty == false ? name! : provider.driver)): \(notice)") }
      }
      for source in environment.sources {
        if let error = source.error {
          add("\(label(environment, source.label)): \(error)")
        } else if source.accounts.isEmpty, !source.unreadProviders.isEmpty {
          add(
            "\(label(environment, source.label)): No Codex, Claude, or Grok accounts. Skipped \(source.unreadProviders.joined(separator: ", ")).")
        } else if source.kind == "http" ? source.quotaAccounts.isEmpty : source.accounts.isEmpty {
          add("\(label(environment, source.label)): No accounts reported.")
        }
        for account in source.accounts {
          let key = "\(environment.id):\(source.id)"
          guard let index = failed.firstIndex(where: { $0.source == key && $0.account == account.id }) else { continue }
          let item = failed.remove(at: index)
          add("\(label(environment, source.label)) · \(item.name): \(notice(item.limits) ?? "")")
        }
      }
    }
    return notices
  }

  static func externalLinks(_ environments: [LimitEnvironment]) -> [ExternalLink] {
    var links: [ExternalLink] = []
    for environment in environments {
      for provider in providersWithLimits(environment.providers) {
        guard let limits = provider.limits, let external = limits.externalUsage, !provider.signedOut else { continue }
        let account = "\(provider.displayName ?? provider.instanceId) on \(environment.label)"
        if let index = links.firstIndex(where: { $0.driver == provider.driver && $0.url == external.url }) {
          links[index].label = external.label
          links[index].message = links[index].message ?? limits.message
          if !links[index].accounts.contains(account) { links[index].accounts.append(account) }
        } else {
          links.append(ExternalLink(driver: provider.driver, label: external.label, url: external.url, message: limits.message, accounts: [account]))
        }
      }
    }
    return links
  }

  /// Each quota source once, as last read, with the server's name when only one reads it.
  static func quotaSources(_ environments: [LimitEnvironment]) -> [(key: String, source: LimitSource, label: String)] {
    var keys: [String] = []
    var sources: [String: (source: LimitSource, places: [String])] = [:]
    for environment in environments {
      for source in environment.sources where source.kind == "http" && !source.quotaAccounts.isEmpty {
        let key = hubIdentity(environment.id, source)
        let seen = sources[key]
        var places = seen?.places ?? []
        if seen == nil { keys.append(key) }
        if !places.contains(environment.label) { places.append(environment.label) }
        sources[key] = (seen.map { $0.source.checkedAt >= source.checkedAt ? $0.source : source } ?? source, places)
      }
    }
    return keys.map { key in
      let (source, places) = sources[key]!
      return (key, source, environments.count > 1 && places.count == 1 ? "\(places[0]) · \(source.label)" : source.label)
    }
  }

  // MARK: Words

  static func duration(_ seconds: TimeInterval) -> String {
    let remaining = max(0, seconds)
    let days = Int(remaining / 86_400)
    let hours = Int(remaining.truncatingRemainder(dividingBy: 86_400) / 3600)
    let minutes = Int(remaining.truncatingRemainder(dividingBy: 3600) / 60)
    if days > 0 { return "\(days)d \(hours)h" }
    if hours > 0 { return "\(hours)h \(minutes)m" }
    // Time left under a minute counts as one, so a countdown never reads "0m" early.
    return "\(remaining > 0 ? max(1, minutes) : 0)m"
  }

  enum ResetStyle { case full, short, refill }

  static func resets(_ window: LimitWindow, now: Date, style: ResetStyle = .full) -> String? {
    guard let at = window.resetsAt else { return nil }
    if at <= now { return "resets now" }
    if at.timeIntervalSince(now) < 60 { return "Resets momentarily" }
    let duration = duration(at.timeIntervalSince(now))
    return switch style {
    case .full: "resets in \(duration)"
    case .short: "in \(duration)"
    case .refill: "↻ \(duration)"
    }
  }

  static func resetChoices(_ credits: ResetCredits, _ target: RedeemTarget, now: Date, compact: Bool = false) -> [ResetChoice] {
    func expires(_ at: Date?) -> String? { at.map { duration($0.timeIntervalSince(now)) } }
    if let options = credits.options, case .instance(let instance, _) = target {
      return options.map { option in
        let left = "\(option.label) · \(option.count) left"
        return ResetChoice(
          id: option.creditId, summary: expires(option.expiresAt).map { "\(left) · expires in \($0)" } ?? left, action: "Use",
          confirmation: "\(option.label): \(option.description) This cannot be undone.", count: option.count,
          target: .instance(instance, creditId: option.creditId))
      }
    }
    let count = credits.count
    let expiry = expires(credits.nextExpiresAt)
    let summary: String
    if count == 0 {
      summary = "No reset credits banked"
    } else if compact {
      summary = expiry.map { "\(count) banked · expires in \($0)" } ?? "\(count) banked"
    } else {
      let banked = "\(count) reset credit\(count == 1 ? "" : "s") banked"
      summary = expiry.map { "\(banked) · next expires in \($0)" } ?? banked
    }
    return [
      ResetChoice(
        id: "next", summary: summary, action: "Use Reset",
        confirmation: "This redeems one credit on your account and clears the current rate-limit windows. It cannot be undone.",
        count: count, target: target)
    ]
  }

  static func outcome(_ outcome: String?) -> String {
    switch outcome {
    case "reset": "Reset applied. Your windows have cleared."
    case "nothingToReset": "Nothing to reset right now."
    case "noCredit": "No reset credit left."
    case "alreadyRedeemed": "That credit was already redeemed."
    default: "Could not use the reset credit."
    }
  }

  // MARK: One thread

  /// The hubs an agent sends its requests through: those at its own address.
  static func hubs(_ provider: LimitProvider, _ sources: [LimitSource]) -> [LimitSource] {
    provider.endpoint.map { endpoint in sources.filter { $0.origin == endpoint } } ?? []
  }

  /// The hub accounts that serve a model: those that list it, else every account of the driver.
  static func routes(_ sources: [LimitSource], driver: String, model: String?) -> (HubAccount) -> Bool {
    // Claude Code's 1M-context suffix is not part of the model a hub routes.
    let full = model.map { $0.replacing(/(?i)\[1m\]$/, with: "") }
    // A thinking suffix such as "gpt-5.2(high)" routes by its base model when one lists it.
    let base = full.map { $0.replacing(/\([^)]*\)$/, with: "") }
    let listed = { (id: String?) in id.map { id in sources.contains { $0.accounts.contains { $0.models?.contains(id) == true } } } ?? false }
    let slug = listed(base) ? base : full
    let lists = { (account: HubAccount) in slug.map { account.models?.contains($0) == true } ?? false }
    let serving = Set(sources.flatMap { $0.accounts.filter(lists).map(\.driver) })
    // Aliases such as "opus" are listed by no hub, so no listing falls back to the driver.
    if serving.isEmpty { return { $0.driver == driver && $0.models?.count != 0 } }
    // An account whose model list was unreadable may serve the model too.
    return { account in account.models != nil ? lists(account) : serving.contains(account.driver) || account.driver == driver }
  }

  private static func isUnreadableHub(_ source: LimitSource) -> Bool {
    source.kind == "cliproxy" && source.error != nil && source.accounts.isEmpty
  }

  static func hasLimits(_ driver: String, _ environment: LimitEnvironment) -> Bool {
    providersWithLimits(environment.providers).contains { $0.driver == driver }
      || environment.sources.contains { $0.accounts.contains { $0.driver == driver } || isUnreadableHub($0) }
  }

  /// What the card shows: the agent's own limits, or its hub's pool when it reads none itself.
  static func cardLimits(_ instanceId: String, in environment: LimitEnvironment, model: String?, now: Date) -> CardLimits? {
    guard let provider = environment.providers.first(where: { $0.instanceId == instanceId }) else { return nil }
    // Only this agent's data: another entry in the report may be a different login.
    var own = threadLimits(instanceId, in: environment, model: model)?.accounts.first { $0.id == instanceId }?.limits
    if own == nil {
      own = provider.limits
      let windows = own?.windows ?? []
      own?.windows = sorted(provider.driver, windows)
    }
    guard let own else { return nil }
    let hubs = hubs(provider, environment.sources)
    if notice(own) == nil || hubs.isEmpty { return .own(own) }
    let routes = routes(hubs, driver: provider.driver, model: model)
    var routed = hubs
    for index in routed.indices { routed[index].accounts = routed[index].accounts.filter(routes) }
    let readable = routed.flatMap(\.accounts).filter { notice($0.limits) == nil }
    if readable.isEmpty { return .own(own) }
    // A signed-in login joins only as a fresher reading of an account the hub routes to.
    let signedIn = environment.providers.filter { provider in
      readable.contains {
        $0.driver == provider.driver && $0.workspaceId == provider.workspaceId && $0.email != nil
          && $0.email?.lowercased() == provider.email?.lowercased()
      }
    }
    let alone = LimitEnvironment(id: "thread-details", label: "", providers: signedIn, sources: routed)
    let pools = pools(accounts([alone]), now: now)
    return pools.isEmpty ? .own(own) : .pool(pools.flatMap { pool in shownWindows(pool).map { (pool.driver, $0) } })
  }

  enum CardLimits {
    case own(Limits)
    case pool([(driver: String, window: PoolWindow)])
  }

  /// Quota sources that say which agent they are about.
  static func threadQuotas(_ instanceId: String, _ sources: [LimitSource]) -> [(id: String, account: String, window: LimitWindow)] {
    sources.filter { $0.kind == "http" }.flatMap { source in
      source.quotaAccounts.filter { $0.instanceId == instanceId }.flatMap { account in
        account.windows.map { ("\(source.id) \(account.id) \($0.id)", account.label, $0) }
      }
    }
  }

  static func threadLimits(_ instanceId: String, in environment: LimitEnvironment, model: String?) -> ThreadLimits? {
    let providers = environment.providers
    let sources = environment.sources
    guard let selected = providers.first(where: { $0.instanceId == instanceId }) else { return nil }
    // Only an agent sent to a hub is known to reach the accounts that hub routes its model to.
    let hubs = hubs(selected, sources)
    let routes: (HubAccount) -> Bool =
      hubs.isEmpty ? { $0.driver == selected.driver } : self.routes(hubs, driver: selected.driver, model: model)
    let shown = hubs.isEmpty ? sources : hubs
    var drivers = Set(shown.flatMap { $0.accounts.filter(routes).map(\.driver) })
    if drivers.isEmpty { drivers.insert(selected.driver) }
    guard drivers.contains(where: { hasLimits($0, environment) }) else { return nil }
    let resolver = Resolver([environment])
    // Behind a hub, a local login counts only when the hub routes to it.
    let routed = hubs.isEmpty ? nil : Set(hubs.flatMap { $0.accounts.filter(routes).compactMap { resolver.resolve(Report($0)) } })
    var keys: [String] = []
    var native: [String: LimitProvider] = [:]
    for provider in providersWithLimits(providers) where drivers.contains(provider.driver) {
      guard let limits = provider.limits else { continue }
      let account = resolver.resolve(Report(provider))
      if let routed, account.map({ routed.contains($0) }) != true { continue }
      let key = account ?? "instance:\(provider.instanceId)"
      guard let previous = native[key]?.limits else {
        keys.append(key)
        native[key] = provider
        continue
      }
      let usable = notice(limits) == nil
      let previousUsable = notice(previous) == nil
      if (usable && !previousUsable) || (usable == previousUsable && limits.checkedAt > previous.checkedAt) { native[key] = provider }
    }
    var accounts: [ThreadLimits.Account] = []
    var covered: Set<String> = []
    for provider in keys.compactMap({ native[$0] }) {
      guard var limits = provider.limits else { continue }
      if !limits.windows.isEmpty, limits.unavailable == nil, let key = resolver.resolve(Report(provider)) { covered.insert(key) }
      limits.windows = sorted(provider.driver, limits.windows)
      let name = provider.displayName?.trimmingCharacters(in: .whitespaces)
      accounts.append(
        ThreadLimits.Account(
          id: provider.instanceId, driver: provider.driver,
          label: "\(name?.isEmpty == false ? name! : provider.driver) [\(provider.instanceId)]", limits: limits))
    }
    var notices: [String] = []
    for source in shown {
      let matching = source.accounts.filter(routes)
      for account in matching {
        if let key = resolver.resolve(Report(account)), covered.contains(key) { continue }
        var limits = account.limits
        limits.windows = sorted(account.driver, limits.windows)
        accounts.append(
          ThreadLimits.Account(
            id: "\(source.id):\(account.id)", driver: account.driver, label: "\(source.label) · \(hubAccountName(account))", limits: limits))
      }
      if let error = source.error, !matching.isEmpty || source.accounts.isEmpty { notices.append("\(source.label): \(error)") }
    }
    return ThreadLimits(accounts: accounts, notices: notices)
  }
}
