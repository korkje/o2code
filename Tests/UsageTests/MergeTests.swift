import Foundation
import T3Kit
import Testing

@testable import Usage

// The cases of T3's usageMerge.test.ts.

private func bucket(
  day: String = "2026-08-07", provider: Provider = .claude, model: String = "claude-fable-5", path: String? = nil,
  cost: Double = 10, savings: Double = 2, pricedCached: Int? = nil, category: CategoryCost? = nil,
  source: CostSource = .modelPriced, records: Int = 5
) -> Bucket {
  Bucket(
    day: day, provider: provider, model: model, sourcePath: path,
    totals: Totals(uncached: 100, cached: 1000, creation: 10, output: 50), cost: cost, cacheSavings: savings,
    pricedCached: pricedCached, category: category, costSource: source, records: records, unpricedRecords: 0)
}

private func source(
  _ provider: Provider = .claude, host: String = "mac", path: String = "/a", volume: String? = nil, physical: String? = nil,
  sessions: Int = 1, status: Source.Status = .ok
) -> Source {
  Source(
    fingerprint: Fingerprint(hostId: host, provider: provider, path: path, volumeId: volume ?? "vol-\(host)", physicalId: physical),
    status: status, sessions: sessions)
}

private func environment(
  _ id: String, _ buckets: [Bucket], _ sources: [Source], version: Int = usageContractVersion,
  readAt: String = "2026-08-07T00:00:00.000Z", filter: JSON? = nil
) -> EnvironmentUsage {
  EnvironmentUsage(
    id: id, label: id,
    summary: Summary(
      version: version, readAt: JSON.parseDate(readAt)!, sinceDay: "2026-08-01", untilDay: "2026-08-31", buckets: buckets,
      sources: sources, modelFilter: filter))
}

@Suite struct MergeTests {
  @Test func tellsMissingRatesFromZeroSavings() {
    let reported = bucket(savings: 0, source: .providerReported)
    func savings(_ buckets: Bucket...) -> CacheSavings {
      Merge.usage(buckets.enumerated().map { index, bucket in environment("\(index)", [bucket], [source(host: "\(index)")]) }).savings
    }
    #expect(savings(reported).status == .unavailable)
    var priced = reported
    priced.pricedCached = 1000
    #expect(savings(priced).status == .complete)
    #expect(savings(priced).amount == 0)
    priced.pricedCached = 0
    #expect(savings(bucket(), priced).status == .partial)
    #expect(savings(bucket(), priced).amount == 2)
    let split = CategoryCost(input: 4, cacheRead: 1, cacheWrite: 1, output: 4)
    #expect(savings(bucket(category: split)).status == .complete)
    // An older server's mixed bucket: records split by category beside an unsplit charge.
    #expect(savings(bucket(category: CategoryCost(input: 4, cacheRead: 1, cacheWrite: 1, output: 1))).status == .partial)
  }

  @Test func countsASharedFolderOnce() {
    let shared = source(path: "/home/theo/.claude")
    let merged = Merge.usage([environment("env-a", [bucket()], [shared]), environment("env-b", [bucket()], [shared])])
    #expect(merged.cost == 10)
    #expect(merged.records == 5)
    #expect(merged.sessions == 1)
    #expect(merged.duplicates.count == 1)
    #expect(merged.contributing == ["env-a"])
  }

  @Test func dropsOnlyTheDuplicatedProvider() {
    let claude = source(path: "/home/theo/.claude")
    let merged = Merge.usage([
      environment("env-a", [bucket()], [claude]),
      environment(
        "env-b", [bucket(), bucket(provider: .codex, model: "gpt-5.6-sol", cost: 4)], [claude, source(.codex, path: "/home/theo/.codex")]),
    ])
    #expect(merged.cost == 14)
    #expect(merged.providers.map(\.provider) == [.claude, .codex])
    #expect(merged.sessions == 2)
    #expect(merged.providers.map(\.sessions) == [1, 1])
  }

  @Test func countsOverlappingRootsOnce() {
    let usage = { (path: String, cost: Double) in bucket(provider: .opencode, path: path, cost: cost) }
    let merged = Merge.usage([
      environment(
        "env-a", [usage("/shared", 10), usage("/a", 2)], [source(.opencode, path: "/shared"), source(.opencode, path: "/a")]),
      environment(
        "env-b", [usage("/shared", 10), usage("/b", 3)], [source(.opencode, path: "/shared"), source(.opencode, path: "/b")]),
    ])
    #expect(merged.cost == 15)
    #expect(merged.sessions == 3)
  }

  @Test func usesTheNewestScanOfAFolder() {
    let shared = source(path: "/home/theo/.claude")
    let both = [
      environment("env-a", [bucket(cost: 4, records: 2)], [shared]),
      environment("env-b", [bucket()], [shared], readAt: "2026-08-07T01:00:00.000Z"),
    ]
    for ordered in [both, both.reversed()] {
      let merged = Merge.usage(ordered)
      #expect(merged.cost == 10)
      #expect(merged.records == 5)
      #expect(merged.sessions == 1)
      #expect(merged.contributing == ["env-b"])
      #expect(merged.duplicates == ["env-a: /home/theo/.claude"])
    }
  }

  @Test func prefersACompleteScanOverANewerPartialOne() {
    let partial = environment(
      "new", [bucket(cost: 4, records: 2)], [source(path: "/h", status: .partial)], readAt: "2026-08-07T01:00:00.000Z")
    let complete = environment("old", [bucket()], [source(path: "/h")])
    for ordered in [[partial, complete], [complete, partial]] {
      let merged = Merge.usage(ordered)
      #expect(merged.cost == 10)
      #expect(merged.contributing == ["old"])
      #expect(merged.duplicates == ["new: /h"])
    }
    #expect(Merge.usage([partial]).cost == 4)
  }

  @Test func keepsNewCellsFromALaterPartialScan() {
    let complete = environment("old", [bucket()], [source(path: "/h")], version: usageMergeSince)
    let cells = [bucket(path: "/h", cost: 4, records: 2), bucket(day: "2026-08-08", path: "/h", cost: 3, records: 1)]
    let partialSource = source(path: "/h", sessions: 2, status: .partial)
    let partial = environment("new", cells, [partialSource], readAt: "2026-08-08T01:00:00.000Z")
    for ordered in [[complete, partial], [partial, complete]] {
      let merged = Merge.usage(ordered)
      #expect(merged.cost == 13)
      #expect(merged.records == 6)
      #expect(merged.sessions == 2)
      #expect(merged.daily.map(\.id) == ["2026-08-07", "2026-08-08"])
      #expect(merged.daily.map(\.cost) == [10, 3])
      #expect(merged.contributing == ordered.map(\.id))
      #expect(merged.duplicates == ["new: /h"])
    }
    // Under another model filter the cells are not missing ones.
    var filtered = partial
    filtered.summary.modelFilter = ["exclude": [["model": "claude-fable-5"]]]
    let merged = Merge.usage([complete, filtered])
    #expect(merged.cost == 10)
    #expect(merged.sessions == 1)
  }

  @Test func namesAServerWithAnOlderContract() {
    let merged = Merge.usage([
      environment("env-a", [bucket()], [source()]),
      environment("env-b", [bucket()], [source(host: "linux", path: "/b")], version: usageMergeSince - 1),
    ])
    #expect(merged.cost == 10)
    #expect(merged.mismatches == [ContractMismatch(environmentId: "env-b", label: "env-b", serverIsBehind: true, version: 3)])
    #expect(merged.mismatches[0].text == "env-b runs an older server version and is excluded from totals.")
  }

  @Test func keepsKnownUsageBesideKindsItDoesNotKnow() throws {
    let text = """
      {"contractVersion":6,"readAt":"2026-08-07T00:00:00.000Z","sinceDay":"2026-08-01","untilDay":"2026-08-31",
      "buckets":[
      {"day":"2026-08-07","provider":"claude","model":"m","costUsd":10,"costSource":"modelPriced","records":5,
      "totals":{"uncachedInputTokens":100,"cachedInputTokens":1000,"cacheCreationTokens":10,"outputTokens":50,"reasoningTokens":20}},
      {"day":"2026-08-07","provider":"future-provider","model":"m","costUsd":100,"costSource":"modelPriced","records":5,"totals":{}},
      {"day":"2026-08-07","provider":"claude","model":"m","costUsd":200,"costSource":"future-pricing","records":5,"totals":{}}],
      "sources":[
      {"fingerprint":{"hostId":"mac","provider":"claude","resolvedHomePath":"/a","volumeId":"v"},"status":"ok","distinctSessions":1},
      {"fingerprint":{"hostId":"mac","provider":"future-provider","resolvedHomePath":"/a","volumeId":"v"},"status":"ok"}]}
      """
    let summary = try #require(Summary(try JSON.parse(text)))
    #expect(summary.buckets.count == 1)
    #expect(summary.sources.count == 1)
    let merged = Merge.usage([EnvironmentUsage(id: "a", label: "a", summary: summary)])
    #expect(merged.cost == 10)
    // Reasoning is part of output and counted once.
    #expect(merged.tokens == 1160)
    #expect(merged.mismatches.isEmpty)
  }

  @Test func keepsTwoMachinesApartWhenHostAndPathCollide() {
    let merged = Merge.usage([
      environment("env-a", [bucket()], [source(path: "/h", volume: "16777220:1234")]),
      environment("env-b", [bucket()], [source(path: "/h", volume: "16777221:9999")]),
    ])
    #expect(merged.cost == 20)
    #expect(merged.duplicates.isEmpty)
  }

  @Test func countsAWindowsFolderSeenThroughWSLOnce() {
    let windows = source(
      host: "MainPC", path: "C:\\Users\\user\\.claude\\projects", volume: "1280555009:3659174697951285",
      physical: "physical-claude-projects", sessions: 142)
    let wsl = source(
      host: "MainPC", path: "/mnt/c/Users/user/.claude/projects", volume: "112:3659174697951287",
      physical: "physical-claude-projects", sessions: 142)
    let both = [
      environment("windows", [bucket(path: windows.fingerprint.path, records: 22433)], [windows]),
      environment("wsl", [bucket(path: wsl.fingerprint.path, records: 22432)], [wsl], readAt: "2026-08-07T00:05:00.000Z"),
    ]
    for ordered in [both, both.reversed()] {
      let merged = Merge.usage(ordered)
      #expect(merged.sessions == 142)
      #expect(merged.records == 22432)
      #expect(merged.cost == 10)
      #expect(merged.contributing == ["wsl"])
      #expect(merged.duplicates == ["windows: \(windows.fingerprint.path)"])
    }
  }

  @Test func addsUpModelsAndUnpricedTokens() {
    var unpriced = bucket(provider: .codex, model: "new", cost: 0, savings: 0, source: .unpriced, records: 2)
    unpriced.unpricedRecords = 2
    var partly = bucket(records: 4)
    partly.unpricedRecords = 1
    let merged = Merge.usage([environment("a", [unpriced, partly], [source(), source(.codex)])])
    let new = merged.models.first { $0.model == "new" }!
    #expect(new.isCostUnknown)
    #expect(new.share(of: .cost) == nil)
    #expect(new.share(of: .tokens) == 0.5)
    #expect(new.costPerMillion == nil)
    let fable = merged.models.first { $0.model == "claude-fable-5" }!
    #expect(fable.isCostPartial)
    #expect(fable.unpricedTokens == 290)
    #expect(fable.cacheHitRate == 1000.0 / 1110.0)
    #expect(merged.unpricedShare == 0.5)
    #expect(merged.unsplitCost == 10)
  }
}

@Suite struct HydrationTests {
  @Test func reusesBucketsOnlyForTheSameRevision() {
    var base = environment("a", [bucket()], []).summary
    base.revision = "1"
    var reply = environment("a", [], []).summary
    reply.revision = "1"
    reply.notModified = true
    #expect(reply.hydrated(from: base).buckets.count == 1)
    reply.revision = "2"
    #expect(reply.hydrated(from: base).buckets.isEmpty)
  }
}
