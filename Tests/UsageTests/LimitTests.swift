import Foundation
import T3Kit
import Testing

@testable import Usage

// The cases of T3's usageLimits.test.ts for what o2code shows.

private func at(_ time: String) -> Date { JSON.parseDate("2026-09-03T\(time):00.000Z")! }
private let now = at("12:00")
private let checked = at("11:00")

private func window(
  _ id: String = "five_hour", _ kind: LimitWindow.Kind = .session, used: Double = 40, resets: Date? = at("14:00"),
  minutes: Int? = 300, label: String = "Session"
) -> LimitWindow {
  LimitWindow(id: id, kind: kind, label: label, usedPercent: used, resetsAt: resets, durationMinutes: minutes)
}

private func weekly(_ id: String = "seven_day", used: Double, resets: Date? = JSON.parseDate("2026-09-06T12:00:00.000Z")) -> LimitWindow {
  LimitWindow(id: id, kind: .weekly, label: "Weekly", usedPercent: used, resetsAt: resets, durationMinutes: 7 * 24 * 60)
}

private func limits(_ windows: [LimitWindow], checked: Date = checked) -> Limits { Limits(checkedAt: checked, windows: windows) }

private func provider(
  _ instance: String = "codex", driver: String = "codex", name: String? = nil, email: String? = nil, workspace: String? = nil,
  _ limits: Limits? = nil
) -> LimitProvider {
  LimitProvider(instanceId: instance, driver: driver, displayName: name, email: email, workspaceId: workspace, limits: limits)
}

private func hub(_ accounts: [HubAccount], id: String = "hub", endpoint: String? = nil, label: String = "hub") -> LimitSource {
  LimitSource(id: id, kind: "cliproxy", label: label, endpoint: endpoint, checkedAt: checked, accounts: accounts)
}

private func account(
  _ id: String, driver: String = "claudeAgent", email: String? = nil, plan: String? = nil, workspace: String? = nil, _ limits: Limits
) -> HubAccount {
  HubAccount(id: id, driver: driver, email: email, plan: plan, workspaceId: workspace, limits: limits)
}

private func laptop(_ providers: [LimitProvider] = [], _ sources: [LimitSource] = []) -> LimitEnvironment {
  LimitEnvironment(id: "env-a", label: "Laptop", providers: providers, sources: sources)
}

private func desktop(_ providers: [LimitProvider] = [], _ sources: [LimitSource] = []) -> LimitEnvironment {
  LimitEnvironment(id: "env-b", label: "Desktop", providers: providers, sources: sources)
}

@Suite struct PaceTests {
  @Test func placesTheClockThroughAWindow() {
    #expect(abs(LimitRules.elapsedShare(window(), now: now)! - 0.6) < 1e-9)
    #expect(LimitRules.paceRemaining(window(), now: now) == 40)
    #expect(LimitRules.pace(window(), now: now) == .under)
    #expect(LimitRules.pace(window(used: 62), now: now) == .on)
    #expect(LimitRules.pace(window(used: 80), now: now) == .ahead)
  }

  @Test func readsDurations() {
    #expect(LimitRules.duration(90_000) == "1d 1h")
    #expect(LimitRules.duration(7_500) == "2h 5m")
    #expect(LimitRules.duration(20) == "1m")
    #expect(LimitRules.duration(0) == "0m")
    #expect(LimitRules.resets(window(), now: now) == "resets in 2h 0m")
    #expect(LimitRules.resets(window(resets: at("11:00")), now: now) == "resets now")
    #expect(LimitRules.resets(window(resets: now.addingTimeInterval(30)), now: now) == "Resets momentarily")
  }
}

@Suite struct AccountTests {
  @Test func namesAccountsByWhatTellsThemApart() {
    func names(_ environments: [LimitEnvironment]) -> Set<String> { Set(LimitRules.names(LimitRules.accounts(environments)).values) }
    func claude(_ id: String, _ name: String?, _ email: String?) -> LimitProvider {
      provider(id, driver: "claudeAgent", name: name, email: email, limits([window()]))
    }
    let one = claude("a", "Claude", "one@example.com"), two = claude("b", "Claude", "two@example.com")
    #expect(names([laptop([one])]) == ["Claude"])
    #expect(names([laptop([one, two])]) == ["one@example.com", "two@example.com"])
    #expect(names([laptop([one, claude("b", "Work", "two@example.com")])]) == ["one@example.com", "Work"])
    #expect(names([laptop([claude("a", "Work", "one@example.com"), claude("b", "work", "two@example.com")])]) == ["one@example.com", "two@example.com"])
    // Without an address, where it is signed in.
    #expect(names([laptop([claude("a", "Claude", nil)]), desktop([claude("a", "Claude", nil)])]) == ["Laptop", "Desktop"])
  }

  @Test func mergesOneAccountFromTwoServersAndAHub() {
    let native = provider(
      "claude", driver: "claudeAgent", name: "Claude", email: "Same@example.com", limits([window()]))
    var other = native
    other.displayName = "Work"
    other.limits = limits([window(used: 55)], checked: at("11:30"))
    let accounts = LimitRules.accounts([
      laptop([native]),
      desktop(
        [other],
        [hub([account("claude-same@example.com.json", email: "same@example.com", plan: "Claude Subscription", limits([window(used: 10)]))])]),
    ])
    #expect(accounts.count == 1)
    #expect(accounts[0].key == "env-a:claude")
    #expect(accounts[0].displayName == "Work")
    #expect(accounts[0].sourceLabel == nil)
    #expect(accounts[0].redeem == LimitAccount.Redeem(environmentId: "env-b", target: .instance("claude", creditId: nil)))
    #expect(accounts[0].places.map(\.label) == ["Laptop", "Desktop"])
    #expect(accounts[0].limits.windows[0].usedPercent == 55)
  }

  @Test func mergesMachinesWithTheSameKey() {
    var keyed = limits([window("go_rolling", used: 3)])
    keyed.fingerprint = "shared-go-key"
    let go = provider("opencode", driver: "opencode", keyed)
    var fresher = go
    fresher.limits?.windows = [window("go_rolling", used: 4)]
    fresher.limits?.checkedAt = at("11:30")
    let accounts = LimitRules.accounts([laptop([go]), desktop([fresher])])
    #expect(accounts.count == 1)
    #expect(accounts[0].places.count == 2)
    #expect(LimitRules.pools(accounts, now: now)[0].windows[0].members.count == 1)
    #expect(accounts[0].limits.windows[0].usedPercent == 4)
    var different = go
    different.limits?.fingerprint = "other-go-key"
    #expect(LimitRules.accounts([laptop([go]), desktop([different])]).count == 2)
    var first = go
    first.email = "same@example.com"
    different.email = "SAME@example.com"
    #expect(LimitRules.accounts([laptop([first]), desktop([different])]).count == 1)
  }

  @Test func takesWindowsFromAFresherHubButCreditsFromTheAgent() {
    var own = limits([window()])
    own.resetCredits = ResetCredits(count: 2)
    let accounts = LimitRules.accounts([
      laptop(
        [provider("claude", driver: "claudeAgent", email: "same@example.com", own)],
        [hub([account("x.json", email: "same@example.com", limits([window(used: 55)], checked: at("11:30")))])])
    ])
    #expect(accounts[0].limits.windows[0].usedPercent == 55)
    #expect(accounts[0].limits.resetCredits?.count == 2)
    #expect(accounts[0].redeem == LimitAccount.Redeem(environmentId: "env-a", target: .instance("claude", creditId: nil)))
    #expect(accounts[0].places.map(\.id) == ["env-a"])
  }

  @Test func redeemsWhereTheShownCreditsCameFrom() {
    var stale = limits([window()])
    stale.resetCredits = ResetCredits(count: 0)
    var fresh = limits([window()], checked: at("11:30"))
    fresh.resetCredits = ResetCredits(count: 2)
    let accounts = LimitRules.accounts([
      laptop([provider(email: "same@example.com", stale)]), desktop([provider(email: "same@example.com", fresh)]),
    ])
    #expect(accounts[0].limits.resetCredits?.count == 2)
    #expect(accounts[0].redeem?.environmentId == "env-b")
  }

  @Test func keepsTwoWorkspacesApart() {
    func login(_ instance: String, _ workspace: String, _ used: Double) -> LimitProvider {
      provider(instance, email: "same@example.com", workspace: workspace, limits([weekly(used: used)]))
    }
    func seat(_ id: String, _ workspace: String?) -> HubAccount {
      account(id, driver: "codex", email: "same@example.com", workspace: workspace, limits([weekly(used: 50)]))
    }
    let accounts = LimitRules.accounts([
      laptop([login("business", "ws-business", 8), login("personal", "ws-plus", 26)], [hub([seat("plus.json", "ws-plus"), seat("x.json", nil)])]),
      desktop([login("personal", "ws-plus", 26)]),
    ])
    #expect(accounts.map(\.key) == ["env-a:business", "env-a:personal", "env-a:hub:x.json"])
    #expect(accounts[0].limits.windows[0].usedPercent == 8)
    #expect(accounts[1].places.map(\.label) == ["Laptop", "Desktop"])
    let anonymous = { (workspace: String) in hub([account("a.json", workspace: workspace, limits([weekly(used: 1)]))]) }
    #expect(
      LimitRules.accounts([laptop([], [anonymous("ws-1")]), desktop([], [anonymous("ws-2")])]).map(\.key)
        == ["env-a:hub:a.json:ws-1", "env-b:hub:a.json:ws-2"])
  }

  @Test func joinsAReportWithoutAWorkspaceToTheOnlyOne() {
    let native = provider(driver: "claudeAgent", email: "same@example.com", workspace: "org-a", limits([window()]))
    let seat = hub([account("claude.json", email: "same@example.com", limits([window()]))])
    let unrelated = provider("codex-2")
    #expect(LimitRules.accounts([laptop([native, unrelated], [seat])]).map(\.key) == ["env-a:codex"])
    var unreadable = native
    unreadable.instanceId = "team"
    unreadable.workspaceId = "org-b"
    unreadable.limits = Limits(checkedAt: checked, unavailable: .probeFailed)
    #expect(LimitRules.accounts([laptop([native, unreadable], [seat])]).map(\.key) == ["env-a:codex", "env-a:hub:claude.json"])
  }

  @Test(arguments: [
    ("http://hub:8317", "laptop-hub", "http://hub:8317", 1),
    ("http://hub:8317", "hub", "http://hub-8317", 2),
    ("http://localhost:8317", "hub", "http://localhost:8317", 2),
  ])
  func namesAHubByItsRemoteAddress(first: String, secondId: String, second: String, count: Int) {
    let seat = account("claude-team-seat.json", limits([window()]))
    let accounts = LimitRules.accounts([laptop([], [hub([seat], endpoint: first)]), desktop([], [hub([seat], id: secondId, endpoint: second)])])
    #expect(accounts.count == count)
    #expect(accounts[0].displayName == "claude-team-seat")
  }

  @Test(arguments: [
    ("http://100.64.0.1:8320/quota", ["Gateway"]),
    ("http://localhost:8320/quota", ["Laptop · Gateway", "Desktop · Gateway"]),
  ])
  func showsAQuotaSourceOncePerAddress(endpoint: String, labels: [String]) {
    func quota(_ checkedAt: Date, _ name: String) -> LimitSource {
      LimitSource(
        id: "hub", kind: "http", label: "Gateway", endpoint: endpoint, checkedAt: checkedAt,
        quotaAccounts: [QuotaAccount(id: "a", label: name, windows: [window()])])
    }
    let sources = LimitRules.quotaSources([laptop([], [quota(checked, "old")]), desktop([], [quota(at("11:30"), "new")])])
    #expect(sources.map(\.label) == labels)
    #expect(sources.last?.source.quotaAccounts.first?.label == "new")
  }

  @Test func namesAFailedAccountOfASharedHubOnce() {
    let shared = hub(
      [account("acct", email: "failed@example.com", Limits(checkedAt: checked, unavailable: .probeFailed))],
      endpoint: "http://100.64.0.1:8317")
    let environments = [laptop([], [shared]), desktop([], [shared])]
    #expect(LimitRules.unshownFailedHubAccounts(environments).map(\.name) == ["failed@example.com"])
    #expect(LimitRules.notices(environments) == ["Laptop · hub · failed@example.com: Could not read limits."])
  }

  @Test(arguments: [(false, 1, 0), (true, 0, 1)])
  func showsGuidanceExactlyOnce(signedOut: Bool, links: Int, notices: Int) {
    let guidance = Limits(
      checkedAt: checked, externalUsage: ExternalUsage(label: "Quota", url: "https://example.com/quota"), unavailable: .unsupported,
      message: "Ask your administrator.")
    var managed = provider("codex", guidance)
    managed.signedOut = signedOut
    #expect(LimitRules.externalLinks([laptop([managed])]).count == links)
    #expect(LimitRules.notices([laptop([managed])]).count == notices)
  }
}

@Suite struct PoolTests {
  private func codexSeat(_ id: String, _ slots: [String]) -> HubAccount {
    account(id, driver: "codex", limits(slots.map { weekly($0, used: 50) }))
  }

  @Test func poolsCodexWindowsByKind() {
    func pooled(_ accounts: [HubAccount]) -> [PoolWindow] {
      LimitRules.pools(LimitRules.accounts([laptop([], [hub(accounts)])]), now: now).first?.windows ?? []
    }
    let business = codexSeat("business", ["primary"])
    let plus = codexSeat("plus", ["secondary"])
    for order in [[business, plus], [plus, business]] {
      #expect(pooled(order).map(\.id) == ["weekly"])
      #expect(pooled(order)[0].members.count == 2)
    }
    #expect(pooled([codexSeat("a", ["secondary"]), codexSeat("b", ["primary", "secondary"])]).map(\.id) == ["weekly", "weekly:secondary"])
  }

  private func own(_ key: String, driver: String = "claudeAgent", _ windows: [LimitWindow]) -> LimitAccount {
    LimitAccount(key: key, driver: driver, displayName: key, places: [], limits: limits(windows))
  }

  @Test func keepsCodexMonthlyUsageApartFromCreditCaps() {
    let monthly = LimitWindow(id: "primary", kind: .monthly, label: "Monthly", usedPercent: 20, durationMinutes: 43_200)
    let individual = LimitWindow(id: "individual", kind: .monthly, label: "Monthly credit limit", usedPercent: 100)
    for accounts in [
      [own("a", driver: "codex", [monthly]), own("b", driver: "codex", [individual])],
      [own("a", driver: "codex", [individual]), own("b", driver: "codex", [monthly])],
      [own("a", driver: "codex", [monthly, individual]), own("b", driver: "codex", [individual])],
      [own("a", driver: "codex", [individual, monthly]), own("b", driver: "codex", [monthly])],
    ] {
      let rows = Dictionary(uniqueKeysWithValues: LimitRules.pools(accounts, now: now)[0].windows.map { ($0.id, $0) })
      #expect(rows.count == 2)
      #expect(rows["monthly"]?.remaining == 80)
      #expect(rows["monthly:individual"]?.remaining == 0)
      #expect(rows["monthly"]?.members.allSatisfy { $0.window.id == "primary" } == true)
    }
    #expect(LimitRules.planWindows("codex", [monthly, individual]).map(\.id) == ["primary"])
  }

  @Test func weighsCodexByPlan() {
    let seats = [("pro", "ChatGPT Pro 200 Subscription", 100.0), ("plus", "ChatGPT Plus Subscription", 0.0)].map {
      account($0.0, driver: "codex", email: "\($0.0)@example.com", plan: $0.1, limits([weekly("secondary", used: $0.2)]))
    }
    let pooled = LimitRules.pools(LimitRules.accounts([laptop([], [hub(seats)])]), now: now)[0].windows[0]
    // Pro 20x holds 20 of the pool's 21 parts.
    #expect(pooled.remaining == 5)
    #expect(pooled.resets.contains { $0.member.account.email == "pro@example.com" && $0.restores == 95 })
  }

  @Test func poolsByIdAndOrdersResetsByWhenTheyLand() {
    let environment = laptop(
      [],
      [
        hub([
          account("a", limits([window(used: 80, resets: at("13:00")), weekly(used: 20)])),
          account("b", limits([window(used: 40)])),
          account("c", driver: "codex", limits([weekly(used: 50)])),
          account("unsupported", Limits(checkedAt: checked, unavailable: .unsupported)),
        ])
      ])
    let accounts = LimitRules.accounts([environment])
    let pools = LimitRules.pools(accounts, now: now)
    #expect(pools.map(\.driver) == ["claudeAgent", "codex"])
    #expect(pools.map(\.accounts.count) == [2, 1])
    let session = pools[0].windows[0]
    let week = pools[0].windows[1]
    #expect(session.id == "five_hour")
    #expect(session.remaining == 40 && session.used == 60)
    #expect(session.pace == .under)
    #expect(session.paceRemaining == 30)
    #expect(session.resets.map(\.member.account.key) == ["env-a:hub:a", "env-a:hub:b"])
    #expect(session.resets.map(\.restores) == [40, 20])
    #expect(week.remaining == 80 && week.members.count == 1)
    #expect(week.columns.map { $0.member != nil } == [true, false])
    #expect(pools[0].accounts.map(\.key) == ["env-a:hub:a", "env-a:hub:b"])

    let untimed = accounts.map { account -> LimitAccount in
      var copy = account
      if copy.key == "env-a:hub:b" { for i in copy.limits.windows.indices { copy.limits.windows[i].resetsAt = nil } }
      return copy
    }
    #expect(LimitRules.pools(untimed, now: now)[0].windows[0].pace == .on)

    let monthly = own("go", [window("five_hour", .monthly, used: 82, resets: JSON.parseDate("2026-09-14T12:00:00Z"), minutes: 43_200)])
    let mixed = LimitRules.pools(accounts + [monthly], now: now)[0]
    #expect(mixed.windows.map(\.kind) == [.session, .weekly, .monthly])
    #expect(mixed.windows.map(\.members.count) == [2, 1, 1])
  }

  @Test(arguments: [([94, 94.3, 97.9, 99.8], 97, 4), ([70, 87, 85.50000000000001, 1e-30, 1e-30], 49, 51)])
  func roundingIgnoresResetOrder(readings: [Double], used: Int, left: Int) {
    let times = readings.indices.map { at("\(13 + $0):00") }
    for order in [times, times.reversed()] {
      let accounts = zip(readings, order).enumerated().map { index, pair in own("\(index)", [window(used: pair.0, resets: pair.1)]) }
      let pooled = LimitRules.pools(accounts, now: now)[0].windows[0]
      #expect(pooled.used == used && pooled.remaining == left)
    }
  }

  // T3's regression #20349: sessions stay visible while the week is spent.
  @Test(arguments: [("claudeAgent", "13:00", 40.0, "14:00", 100), ("claudeAgent", "15:00", 100, "15:00", 100), ("codex", "15:00", 40, "14:00", 60)])
  func blocksASessionWhoseWeekIsSpent(driver: String, reset: String, used: Double, usable: String, restores: Int) {
    let codex = driver == "codex"
    let blocked = own(
      "a", driver: driver,
      [window(codex ? "primary" : "five_hour", used: used, resets: at(reset)), weekly(codex ? "secondary" : "seven_day", used: 100, resets: at("14:00"))])
    let session = LimitRules.pools([blocked], now: now)[0].windows[0]
    #expect(session.remaining == 0)
    #expect(session.resets[0].at == at(usable))
    #expect(session.resets[0].restores == restores)
  }

  @Test(arguments: [false, true]) func groupsAntigravityFamilies(unnamed: Bool) {
    let first = unnamed ? "alpha" : "zeta"
    let firstLabel = unnamed ? "Antigravity" : "Gemini Models"
    let secondLabel = unnamed ? "Antigravity" : "Claude and GPT models"
    let interleaved = [
      weekly("\(first)-weekly", used: 55),
      window("beta-5h", used: 10, label: "\(secondLabel) · 5-hour"),
      window("\(first)-5h", used: 80, label: "\(firstLabel) · 5-hour"),
      weekly("beta-weekly", used: 25),
    ]
    var labelled = interleaved
    labelled[0].label = unnamed ? "Antigravity weekly" : "Weekly"
    labelled[3].label = unnamed ? "Antigravity weekly" : "Claude and GPT weekly"
    let expected = ["\(first)-5h", "\(first)-weekly", "beta-5h", "beta-weekly"]
    let pool = LimitRules.pools([own("a", driver: "antigravity", labelled)], now: now)[0]
    #expect(pool.windows.map(\.id) == expected)
    let agent = provider("antigravity", driver: "antigravity", limits(labelled))
    let report = LimitRules.threadLimits("antigravity", in: laptop([agent]), model: nil)
    #expect(report?.accounts[0].limits.windows.map(\.id) == expected)
  }

  @Test func hidesCursorsTotalBesideItsParts() {
    let parts = own("a", driver: "cursor", [window("totalPercentUsed", .monthly), window("apiPercentUsed", .monthly), window("autoPercentUsed", .monthly)])
    let pool = LimitRules.pools([parts], now: now)[0]
    #expect(LimitRules.shownWindows(pool).map(\.id) == ["autoPercentUsed", "apiPercentUsed"])
    #expect(LimitRules.title(of: LimitRules.shownWindows(pool)[0], in: pool).label == "Cursor Models")
  }
}

@Suite struct ThreadLimitTests {
  private let selected = provider(email: "same@example.com", limits([window()]))
  private func sources(credits: Bool = false) -> [LimitSource] {
    func seat(_ id: String, driver: String = "codex", email: String? = nil, plan: String? = nil) -> HubAccount {
      var reading = limits([window()])
      if credits { reading.resetCredits = ResetCredits(count: 2, nextCreditId: "\(id)-credit") }
      return account(id, driver: driver, email: email, plan: plan, reading)
    }
    var source = hub([seat("duplicate", email: "SAME@example.com"), seat("oss", plan: "Codex OSS"), seat("other-provider", driver: "claude")], label: "Accounts")
    source.origin = "http://hub:8317"
    return [source]
  }

  @Test func keepsUnidentifiedAgentsApartByDriver() {
    let work = provider("codex-work", name: "Work", limits([window()]))
    let other = provider("claude", driver: "claude", limits([window()]))
    let report = LimitRules.threadLimits("codex", in: laptop([selected, work, other], sources()), model: nil)!
    #expect(report.accounts.map(\.id) == ["codex", "codex-work", "hub:oss"])
    #expect(report.accounts[2].label == "Accounts · oss")
    #expect(report.notices.isEmpty)
  }

  @Test func supportsASourceOnlyProvider() {
    #expect(LimitRules.threadLimits("codex", in: laptop([provider()], sources()), model: nil)?.accounts.map(\.id) == ["hub:duplicate", "hub:oss"])
    var failed = selected
    failed.limits?.unavailable = .probeFailed
    #expect(
      LimitRules.threadLimits("codex", in: laptop([failed], sources()), model: nil)?.accounts.map(\.id)
        == ["codex", "hub:duplicate", "hub:oss"])
    #expect(LimitRules.threadLimits("codex", in: laptop([provider()]), model: nil) == nil)
    var disabled = selected
    disabled.enabled = false
    #expect(LimitRules.threadLimits("codex", in: laptop([disabled]), model: nil) == nil)
  }

  @Test func poolsTheHubWhenTheAgentReadsNoLimitsItself() {
    var sent = provider("codex", Limits(checkedAt: checked, unavailable: .unsupported))
    sent.endpoint = "http://hub:8317"
    guard case .pool(let windows) = LimitRules.cardLimits("codex", in: laptop([sent], sources()), model: nil, now: now) else {
      Issue.record("expected the hub's pool")
      return
    }
    #expect(windows.map(\.window.id) == ["session"])
    #expect(windows[0].window.members.count == 2)
  }

  @Test func offersResetsAsOneOrByKind() {
    var credits = ResetCredits(count: 2, nextExpiresAt: at("14:00"))
    let next = LimitRules.resetChoices(credits, .instance("codex", creditId: nil), now: now)
    #expect(next.map(\.summary) == ["2 reset credits banked · next expires in 2h 0m"])
    #expect(next[0].action == "Use Reset")
    credits.options = [.init(creditId: "w", label: "Weekly reset", description: "Clears the week.", count: 1)]
    let chosen = LimitRules.resetChoices(credits, .instance("codex", creditId: nil), now: now)
    #expect(chosen.map(\.summary) == ["Weekly reset · 1 left"])
    #expect(chosen[0].confirmation == "Weekly reset: Clears the week. This cannot be undone.")
    #expect(chosen[0].target.json == ["instanceId": "codex", "creditId": "w"])
    #expect(LimitRules.resetChoices(ResetCredits(count: 0), .instance("codex", creditId: nil), now: now)[0].summary == "No reset credits banked")
  }

  @Test func readsLimitsAsTheServerSendsThem() throws {
    let json = try JSON.parse(
      #"{"instanceId":"codex","driver":"codex","enabled":true,"installed":true,"auth":{"status":"authenticated","email":"a@example.com","label":"ChatGPT Plus Subscription"},"usageLimits":{"checkedAt":"2026-09-03T11:00:00.000Z","windows":[{"id":"primary","kind":"session","label":"Session","usedPercent":12,"windowDurationMins":300},{"id":"new","kind":"fortnightly","label":"?","usedPercent":1}],"resetCredits":{"availableCount":1}}}"#
    )
    let provider = try #require(LimitProvider(json))
    #expect(provider.plan == "ChatGPT Plus Subscription")
    #expect(provider.limits?.windows.map(\.id) == ["primary"])
    #expect(provider.limits?.resetCredits?.count == 1)
  }
}

struct ShownAmountTests {
  @Test func consumedTurnsTheAmountRound() {
    #expect(LimitRules.shown(30, used: false) == 30)
    #expect(LimitRules.shown(30, used: true) == 70)
    #expect(LimitRules.amount(30, used: false) == "30% left")
    #expect(LimitRules.amount(30, used: true) == "70% used")
  }
}
