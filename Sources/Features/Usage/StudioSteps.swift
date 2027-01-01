import AppKit
import O2Core
import T3Kit

/// Steps for dev/studio.sh: made-up limits, which need a real sign-in otherwise, and what a run
/// cannot click or hover.
enum StudioSteps {
  static let all: [String: (String, NSWindow, AppModel) async -> Void] = [
    // usage-limits:<file> with {"providers":[…],"usageLimitSources":[…]} for the server so named in
    // "server", else the first. "now+2h" in a time is that far from now.
    "usage-limits": { @MainActor path, _, model in
      guard var text = try? String(contentsOfFile: path, encoding: .utf8) else { return print("usage-limits: cannot read \(path)") }
      for match in text.matches(of: /now([+-])(\d+)([mhd])/).reversed() {
        let unit = match.3 == "m" ? 60.0 : match.3 == "h" ? 3600.0 : 86_400.0
        let offset = (match.1 == "+" ? 1.0 : -1.0) * (Double(match.2) ?? 0) * unit
        text.replaceSubrange(match.range, with: JSON.date(.now.addingTimeInterval(offset)).string!)
      }
      guard let json = try? JSON.parse(text) else { return print("usage-limits: not JSON") }
      for entry in json.array ?? [json] {
        let index = entry["server"]?.int ?? 0
        guard model.servers.indices.contains(index) else { continue }
        UsageStore.shared.madeUp[model.servers[index].id] = (
          (entry["providers"]?.array ?? []).compactMap(LimitProvider.init),
          (entry["usageLimitSources"]?.array ?? []).compactMap(LimitSource.init))
      }
    },
    // usage-old:<index> makes that machine refuse the summary as an older T3 does.
    "usage-old": { @MainActor value, _, model in
      guard let index = Int(value), model.servers.indices.contains(index) else { return }
      UsageStore.shared.madeOld.insert(model.servers[index].id)
    },
    // usage-used:on|off shows what is used in place of what is left, for this run only.
    "usage-used": { @MainActor value, _, _ in
      Choices.shared.showsUsedLimits = value == "on"
    },
    "usage-card": { @MainActor value, _, _ in Choices.shared.show(.usage, value == "on") },
    "usage-metric": { @MainActor value, _, _ in Metric(rawValue: value).map { UsageStore.shared.metric = $0 } },
    "usage-period": { @MainActor value, _, _ in Int(value).flatMap(Period.init(rawValue:)).map { UsageStore.shared.period = $0 } },
    // usage-scroll:totals|shares|models|time|chart|notices|pool-<driver>|split-model|hover-<n>|account-<driver>
    "usage-scroll": { @MainActor value, _, _ in
      UsageStore.shared.anchor = nil
      try? await Task.sleep(for: .milliseconds(100))
      UsageStore.shared.anchor = value
    },
    // usage-sheet:prices|model|close
    "usage-sheet": { @MainActor value, _, model in
      let store = UsageStore.shared
      let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
      switch parts.first {
      case "prices": store.sheet = .prices(adding: parts.count > 1 ? parts[1] : nil)
      case "model":
        let models = Merge.usage(store.usage(store.servers(in: model))).models
        (models.first { $0.model == parts.last } ?? models.first).map { store.sheet = .model($0.id) }
      default: store.sheet = nil
      }
    },
    "usage-hide": { @MainActor value, _, _ in UsageStore.shared.hidden = Set(value.split(separator: ",").compactMap { Provider(rawValue: String($0)) }) },
    "usage-machines": { @MainActor value, _, model in
      UsageStore.shared.selected = value == "all" ? nil : Set(value.split(separator: ",").compactMap { Int($0) }.compactMap {
        model.servers.indices.contains($0) ? model.servers[$0].id : nil
      })
    },
    // usage-answer:allow|deny answers the access question as its buttons do.
    "usage-answer": { @MainActor value, _, model in
      let store = UsageStore.shared
      let prompts = store.accessPrompts(store.servers(in: model))
      let failure = await store.answer(prompts, allowed: value == "allow" ? Set(prompts.map(\.id)) : [], model: model)
      print("usage-answer: \(prompts.count) asked, \(failure ?? "saved")")
    },
    "usage-state": { @MainActor _, _, model in
      let store = UsageStore.shared
      let merged = Merge.usage(store.usage(store.servers(in: model)))
      print(
        "usage-state: metric=\(store.metric.rawValue) period=\(store.period.rawValue) shown=\(store.shown.rawValue) reading=\(store.isReading(store.servers(in: model))) cost=\(Format.usd(merged.cost)) tokens=\(merged.tokens) sessions=\(merged.sessions) records=\(merged.records) models=\(merged.models.count) duplicates=\(merged.duplicates.count) prompts=\(store.accessPrompts(store.servers(in: model)).count)"
      )
      for server in store.servers(in: model) {
        print("usage-state: \(server.name) \(server.status) error=\(store.reading(server)?.error ?? "-")")
      }
    },
  ]
}
