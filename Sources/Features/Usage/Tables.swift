import O2Core
import SwiftUI

/// The models with T3's columns, the cache hit rate and what the cache saved. Return or a double
/// click opens one.
struct ModelTable: View {
  let models: [ModelTotals]
  let metric: Metric
  private let store = UsageStore.shared
  @State private var selection: ModelKey?

  private struct Row: Identifiable {
    var rank: Int
    var model: ModelTotals
    var id: ModelKey { model.id }
  }

  var body: some View {
    let sorted = metric == .tokens ? models.stableSorted { $0.tokens != $1.tokens ? $0.tokens > $1.tokens : $0.cost > $1.cost } : models
    let rows = sorted.enumerated().map { Row(rank: $0.offset + 1, model: $0.element) }
    Table(rows, selection: $selection) {
      TableColumn("#") { Text("\($0.rank)").foregroundStyle(.secondary).monospacedDigit() }.width(18)
      TableColumn("Model") { row in
        HStack(spacing: 6) {
          AgentMark(driver: row.model.provider.driver, name: row.model.provider.label).frame(width: 14, height: 14)
          Text(row.model.model).lineLimit(1).truncationMode(.middle)
        }
        .help("\(row.model.model), \(row.model.provider.label)")
        .accessibilityElement(children: .ignore).accessibilityLabel("\(row.model.model), \(row.model.provider.label)")
      }
      .width(min: 100, ideal: 140)
      TableColumn("Cost") { row in
        number(row.model.isCostUnknown ? "Unpriced" : "\(row.model.isCostPartial ? "≥ " : "")\(Format.usd(row.model.cost))")
          .help(row.model.isCostPartial ? "Part of this model’s usage has no known price." : "")
      }
      .width(min: 56, ideal: 58, max: 96)
      TableColumn("Share") { row in number(row.model.share(of: metric).map { Format.percent($0) } ?? "") }.width(min: 40, ideal: 42, max: 72)
      TableColumn("Tokens") { row in
        number(Format.tokens(row.model.tokens)).help(Format.count(row.model.tokens))
      }
      .width(min: 44, ideal: 46, max: 80)
      TableColumn("Cache hit") { row in number(row.model.cacheHitRate.map { Format.percent($0) } ?? "–") }.width(min: 60, ideal: 62, max: 84)
      TableColumn("Savings") { row in number(row.model.savings.text) }.width(min: 74, ideal: 76, max: 110)
    }
    .contextMenu(forSelectionType: ModelKey.self) { keys in
      if let key = keys.first {
        Button("Show Details") { store.sheet = .model(key) }
        Button("Set Price…") { store.sheet = .prices(adding: key.model) }
      }
    } primaryAction: { keys in
      if let key = keys.first { store.sheet = .model(key) }
    }
    .scrollDisabled(true)
    .frame(height: CGFloat(rows.count) * 24 + 32)
    .accessibilityLabel("Models")
  }

  private func number(_ text: String) -> some View {
    Text(text).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing).lineLimit(1)
  }
}

/// The same figures by day or hour, newest first.
struct TimeTable: View {
  let merged: MergedUsage
  let window: Window

  var body: some View {
    let periods = Array((window.hourly ? merged.hourly : merged.daily).reversed())
    let providers = Provider.allCases.filter { provider in periods.contains { $0.byProvider[provider] != nil } }
    let hours = periods.map(\.id).reversed() as [String]
    Table(periods) {
      TableColumn(window.hourly ? "Hour" : "Day") { period in
        Text(window.hourly ? Format.breakdownHour(period.id, in: hours) : Format.day(period.id))
      }
      .width(min: 60, ideal: 72)
      TableColumnForEach(providers, id: \.self) { provider in
        TableColumn(provider.label) { (period: PeriodTotals) in number(period.byProvider[provider].map { Format.usd($0.cost) } ?? "–") }
          .width(min: 50, ideal: 70)
      }
      TableColumn("Total") { period in number(Format.usd(period.cost)) }.width(min: 50, ideal: 70)
      TableColumn("Tokens") { period in number(Format.tokens(period.tokens)).help(Format.count(period.tokens)) }.width(min: 46, ideal: 64)
    }
    .scrollDisabled(true)
    .frame(height: CGFloat(periods.count) * 24 + 32)
    .accessibilityLabel(window.hourly ? "Usage by hour" : "Usage by day")
  }

  private func number(_ text: String) -> some View {
    Text(text).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
  }
}
