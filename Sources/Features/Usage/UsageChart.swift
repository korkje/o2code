import Charts
import SwiftUI
import T3Kit

/// Cost or tokens over the window, stacked by model or provider. The pointer or the arrow keys
/// pick a day and show its exact figures.
struct UsageChart: View {
  let periods: [PeriodTotals]
  let window: Window
  let metric: Metric
  /// Ranked, which decides the models that get their own colour.
  let models: [ModelTotals]
  let title: String
  /// One model's own chart has nothing to split.
  var splittable = true

  @State private var split = Split.provider
  @State private var picked: String?
  @FocusState private var focused: Bool
  private let store = UsageStore.shared

  enum Split { case model, provider }

  private struct Series: Equatable {
    var name: String
    var color: Color
  }

  private struct Mark: Identifiable {
    var key: String
    var series: String
    var value: Double
    var id: String { "\(key) \(series)" }
  }

  private static let modelColors: [Color] = [.orange, .blue, .green, .purple, .teal, .pink, .indigo]
  private static let other = "Other models"

  /// Every slot of the window, also the quiet ones.
  private var keys: [String] {
    if let since = window.sinceTime, let until = window.untilTime {
      let slots = Format.hourStarts(from: since, until: until)
      let extra = periods.map(\.id).filter { !slots.contains($0) }
      return (slots + extra).sorted { (JSON.parseDate($0) ?? .distantPast) < (JSON.parseDate($1) ?? .distantPast) }
    }
    return Format.days(from: window.sinceDay, through: window.untilDay)
  }

  private var named: [ModelTotals] {
    Array(models.stableSorted { metric == .tokens ? $0.tokens > $1.tokens : $0.cost > $1.cost }.prefix(Self.modelColors.count))
  }

  private func modelName(_ model: ModelKey) -> String {
    let twice = models.filter { $0.model == model.model }.count > 1
    return twice ? "\(model.model) (\(model.provider.label))" : model.model
  }

  private var series: [Series] {
    if split == .provider || !splittable {
      return Provider.allCases.filter { provider in periods.contains { $0.byProvider[provider] != nil } }
        .map { Series(name: $0.label, color: $0.color) }
    }
    // Colours go by name, so a change of order does not repaint a model.
    let own = named.map(\.id).sorted { modelName($0) < modelName($1) }
    var list = own.enumerated().map { Series(name: modelName($1), color: Self.modelColors[$0]) }
    // Only when the rest adds something: unpriced models are all nothing in cost.
    if models.contains(where: { !own.contains($0.id) && (metric == .tokens ? $0.tokens > 0 : $0.cost > 0) }) {
      list.append(Series(name: Self.other, color: .gray))
    }
    return list
  }

  private func value(_ spend: Spend) -> Double { metric == .tokens ? Double(spend.tokens) : spend.cost }

  private func values(_ period: PeriodTotals) -> [(String, Double)] {
    if split == .provider || !splittable {
      return Provider.allCases.compactMap { provider in period.byProvider[provider].map { (provider.label, value($0)) } }
    }
    let own = Set(named.map(\.id))
    var rest = 0.0
    var list: [(String, Double)] = []
    for (key, spend) in period.byModel {
      if own.contains(key) { list.append((modelName(key), value(spend))) } else { rest += value(spend) }
    }
    if rest > 0 { list.append((Self.other, rest)) }
    return list
  }

  private func text(_ value: Double) -> String { metric == .tokens ? "\(Format.count(value)) tokens" : Format.usd(value) }

  private func label(_ key: String) -> String {
    window.hourly ? Format.relativeHour(key, to: window.untilTime ?? key) : Format.day(key)
  }

  var body: some View {
    let keys = keys
    let series = series
    let byId = Dictionary(periods.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    let order = series.map(\.name)
    let marks = keys.flatMap { key -> [Mark] in
      guard let period = byId[key] else { return [] }
      return values(period).sorted { (order.firstIndex(of: $0.0) ?? 0) < (order.firstIndex(of: $1.0) ?? 0) }
        .map { Mark(key: key, series: $0.0, value: $0.1) }
    }
    let step = max(1, Int((Double(keys.count) / 7).rounded(.up)))
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        if splittable {
          Picker("Split by", selection: $split) {
            Text("Provider").tag(Split.provider)
            Text("Model").tag(Split.model)
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityLabel("Split chart by")
        }
      }
      Chart {
        ForEach(marks) { mark in
          BarMark(x: .value("Time", mark.key), y: .value(metric.label, mark.value), width: .ratio(0.7))
            .foregroundStyle(by: .value("Series", mark.series))
            .opacity(picked == nil || picked == mark.key ? 1 : 0.4)
            .accessibilityLabel("\(label(mark.key)), \(mark.series)")
            .accessibilityValue(text(mark.value))
        }
        if let picked {
          RuleMark(x: .value("Time", picked))
            .foregroundStyle(.clear)
            .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
              readout(picked, byId[picked], order)
            }
        }
      }
      .chartXScale(domain: keys)
      .chartForegroundStyleScale(domain: order, range: series.map(\.color))
      .chartLegend(splittable || series.count > 1 ? .visible : .hidden)
      .chartXAxis {
        AxisMarks(values: keys.enumerated().filter { $0.offset % step == 0 }.map(\.element)) { axis in
          AxisValueLabel {
            // A label at the edge of the plot would otherwise be cut to an ellipsis.
            if let key = axis.as(String.self) { Text(window.hourly ? Format.hour(key) : Format.day(key)).fixedSize() }
          }
        }
      }
      .chartYAxis {
        AxisMarks(position: .leading) { axis in
          AxisGridLine()
          AxisValueLabel {
            if let value = axis.as(Double.self) {
              Text(metric == .tokens ? Format.tokens(value) : "$\(value < 10 && value != value.rounded() ? String(format: "%.2f", value) : Format.count(value))")
            }
          }
        }
      }
      .chartOverlay { proxy in
        GeometryReader { geometry in
          Rectangle().fill(.clear).contentShape(.rect)
            .onContinuousHover { phase in
              switch phase {
              case .active(let point):
                guard let plot = proxy.plotFrame else { return }
                picked = proxy.value(atX: point.x - geometry[plot].origin.x, as: String.self)
              case .ended:
                if !focused { picked = nil }
              }
            }
            .onTapGesture { focused = true }
        }
      }
      .frame(height: 220)
      .focusable().focused($focused)
      .onMoveCommand { move($0, keys) }
      .onChange(of: focused) { if !focused { picked = nil } }
      // A day or hour picked in one window is not in the next, which would leave every bar dimmed.
      .onChange(of: keys) { picked = nil }
      .onChange(of: store.anchor, initial: true) {
        // A studio run cannot hover, so it names the slot, counted from the newest.
        if let slot = store.anchor.flatMap({ $0.hasPrefix("hover-") ? Int($0.dropFirst(6)) : nil }), slot < keys.count {
          picked = keys[keys.count - 1 - slot]
          split = .provider
        }
        if store.anchor == "split-model" { split = .model }
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(title)
      .accessibilityHint("Use the left and right arrow keys to read each \(window.hourly ? "hour" : "day").")
    }
  }

  private func move(_ direction: MoveCommandDirection, _ keys: [String]) {
    guard direction == .left || direction == .right, !keys.isEmpty else { return }
    let current = picked.flatMap(keys.firstIndex(of:))
    let next = current.map { $0 + (direction == .left ? -1 : 1) } ?? keys.count - 1
    let key = keys[min(max(next, 0), keys.count - 1)]
    picked = key
    let period = periods.first { $0.id == key }
    let total = metric == .tokens ? Double(period?.tokens ?? 0) : period?.cost ?? 0
    let parts = period.map { values($0).map { "\($0.0) \(text($0.1))" }.joined(separator: ", ") } ?? ""
    AccessibilityNotification.Announcement("\(label(key)), \(text(total)). \(parts)").post()
  }

  private func readout(_ key: String, _ period: PeriodTotals?, _ order: [String]) -> some View {
    let parts = period.map { values($0).filter { $0.1 > 0 }.sorted { $0.1 > $1.1 } } ?? []
    let total = metric == .tokens ? Double(period?.tokens ?? 0) : period?.cost ?? 0
    let colors = Dictionary(series.map { ($0.name, $0.color) }, uniquingKeysWith: { $1 })
    return VStack(alignment: .leading, spacing: 3) {
      Text(label(key)).font(.callout.weight(.semibold))
      ForEach(parts, id: \.0) { part in
        HStack(spacing: 6) {
          Circle().fill(colors[part.0] ?? .gray).frame(width: 7, height: 7)
          Text(part.0)
          Spacer(minLength: 12)
          Text(text(part.1)).monospacedDigit()
        }
      }
      if parts.count != 1 {
        HStack {
          Text("Total")
          Spacer(minLength: 12)
          Text(text(total)).monospacedDigit()
        }
      }
    }
    .font(.callout)
    .padding(8)
    .fixedSize()
    .background(.regularMaterial, in: .rect(cornerRadius: 8))
    .shadow(radius: 4, y: 1)
  }
}
