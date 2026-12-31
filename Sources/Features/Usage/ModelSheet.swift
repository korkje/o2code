import O2Core
import SwiftUI

/// Everything about one model in the chosen window.
struct ModelSheet: View {
  @Environment(AppModel.self) private var model
  let id: ModelKey
  private let store = UsageStore.shared

  var body: some View {
    let environments = store.usage(store.servers(in: model))
    let all = Merge.usage(environments)
    let own = Merge.usage(
      environments.map { environment in
        var copy = environment
        copy.summary.buckets.removeAll { $0.provider != id.provider || $0.model != id.model }
        return copy
      })
    let totals = all.models.first { $0.id == id }
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 2) {
        Text(id.model).font(.title2.weight(.semibold)).textSelection(.enabled)
        Text(totals.map { $0.isCostUnknown ? id.provider.label : "\(id.provider.label) · \(Format.percent($0.costShare)) of cost" } ?? id.provider.label)
          .foregroundStyle(.secondary)
      }
      .padding([.horizontal, .top], 20).padding(.bottom, 12)
      ScrollView {
        if let totals {
          details(totals, own).padding(.horizontal, 20).padding(.bottom, 12)
        } else {
          Text("No activity in this window.").foregroundStyle(.secondary).padding(20)
        }
      }
      Divider()
      HStack {
        if let totals, totals.unpricedTokens >= 0.5 {
          let count = Int(totals.unpricedTokens.rounded())
          Text("\(Format.count(count)) token\(count == 1 ? " has" : "s have") no known price").foregroundStyle(.secondary).font(.callout)
        }
        Spacer()
        Button("Set Price…") {
          let name = id.model
          store.sheet = nil
          // One sheet closes before the next opens.
          Task { store.sheet = .prices(adding: name) }
        }
        Button("Done") { store.sheet = nil }.keyboardShortcut(.defaultAction)
      }
      .padding(12)
    }
    .frame(width: 560, height: 560)
    .onExitCommand { store.sheet = nil }
  }

  private func details(_ totals: ModelTotals, _ own: MergedUsage) -> some View {
    let window = Window(store.period)
    let metric: Metric = totals.isCostUnknown || store.metric == .tokens ? .tokens : .cost
    return VStack(alignment: .leading, spacing: 20) {
      HStack(alignment: .top, spacing: 28) {
        Figure(label: "Cost", value: totals.isCostUnknown ? "Unpriced" : "\(totals.isCostPartial ? "≥ " : "")\(Format.usd(totals.cost))")
        Figure(label: "Tokens", value: Format.tokens(totals.tokens), exact: Format.count(totals.tokens))
        Figure(label: "Per 1M tokens", value: totals.costPerMillion.map(Format.usd) ?? "Unavailable")
        Figure(label: "Cache hit", value: totals.cacheHitRate.map { Format.percent($0) } ?? "Unavailable")
      }
      UsageChart(
        periods: window.hourly ? own.hourly : own.daily, window: asked(window), metric: metric, models: own.models,
        title: "\(window.hourly ? "Hourly" : "Daily") \(metric == .tokens ? "processed tokens" : "cost")", splittable: false)
      if !totals.isCostUnknown { Shares(merged: own, metric: .cost) }
      Shares(merged: own, metric: .tokens)
    }
  }

  private func asked(_ fallback: Window) -> Window {
    var window = fallback
    if let input = store.servers(in: model).compactMap({ store.reading($0)?.input }).first {
      window.sinceDay = input["sinceDay"]?.string ?? window.sinceDay
      window.untilDay = input["untilDay"]?.string ?? window.untilDay
      window.sinceTime = input["sinceTime"]?.string
      window.untilTime = input["untilTime"]?.string
    }
    return window
  }
}
