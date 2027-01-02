import O2Core
import SwiftUI
import T3Kit

extension Provider {
  /// Follows the provider, never its rank, so filtering cannot repaint the others.
  var color: Color {
    switch self {
    case .claude: .orange
    case .codex: .blue
    case .grok: .brown
    case .cursor: .gray
    case .opencode: .green
    case .antigravity: .purple
    case .pi: .teal
    case .muse: .indigo
    case .githubCopilot: .pink
    }
  }
}

/// Cost and tokens: totals by provider, the chart over time, and the breakdowns.
struct OverviewView: View {
  let servers: [Server]
  private let store = UsageStore.shared
  @State private var breakdown = Breakdown.model

  private enum Breakdown { case model, time }

  var body: some View {
    let environments = store.usage(servers)
    let merged = Merge.usage(environments)
    let online = servers.filter { $0.status == .online }
    if environments.isEmpty {
      waiting(online)
    } else if merged.records == 0, merged.tokens == 0 {
      if online.contains(where: { store.reading($0)?.loading == true }) {
        ProgressView("Reading usage…").frame(maxWidth: .infinity).padding(.top, 60)
      } else {
        VStack(spacing: 24) {
          sharing
          ContentUnavailableView(
            "No Activity", systemImage: "chart.bar.xaxis", description: Text("No activity in this window.")
          ).frame(maxWidth: .infinity).padding(.top, 40)
        }
      }
    } else {
      figures(merged)
    }
  }

  /// A ChatGPT plan other apps share is managed at ChatGPT.
  @ViewBuilder private var sharing: some View {
    if !store.hidden.contains(.codex), LimitRules.sharesChatGpt(store.limitEnvironments(servers)) {
      HStack {
        Text("ChatGPT shared usage").foregroundStyle(.secondary)
        Spacer()
        Link("Manage Usage", destination: LimitRules.chatGptUsage)
      }
      .font(.callout)
    }
  }

  @ViewBuilder private func waiting(_ online: [Server]) -> some View {
    if online.isEmpty {
      // Nothing failed and there is nothing to try again while no chosen machine is connected.
      if servers.contains(where: { $0.status == .connecting }) {
        ProgressView("Connecting…").frame(maxWidth: .infinity).padding(.top, 60)
      } else {
        ContentUnavailableView(
          "Not Connected", systemImage: "wifi.slash", description: Text("Usage shows when a selected machine is connected.")
        ).frame(maxWidth: .infinity).padding(.top, 40)
      }
    } else if online.contains(where: { store.reading($0)?.error == nil }) {
      ProgressView("Reading usage…").frame(maxWidth: .infinity).padding(.top, 60)
    } else {
      ContentUnavailableView {
        Label("Couldn’t Load Usage", systemImage: "chart.bar.xaxis")
      } description: {
        Text(
          online.compactMap { server in store.reading(server)?.error.map { online.count > 1 ? "\(server.name): \($0)" : $0 } }
            .joined(separator: "\n"))
      } actions: {
        Button("Try Again") { Task { await store.refresh(servers) } }
      }
      .frame(maxWidth: .infinity).padding(.top, 40)
    }
  }

  private var window: Window {
    // The window that was asked, so the hours line up with the answers.
    let asked = servers.compactMap { store.reading($0)?.input }.first
    var window = Window(store.shown)
    if let since = asked?["sinceDay"]?.string, let until = asked?["untilDay"]?.string {
      window.sinceDay = since
      window.untilDay = until
      window.sinceTime = asked?["sinceTime"]?.string
      window.untilTime = asked?["untilTime"]?.string
    }
    return window
  }

  @ViewBuilder private func figures(_ merged: MergedUsage) -> some View {
    let metric = store.metric
    let window = window
    VStack(alignment: .leading, spacing: 24) {
      total(merged, metric)
      sharing
      providers(merged, metric)
      UsageChart(
        periods: window.hourly ? merged.hourly : merged.daily, window: window, metric: metric, models: merged.models,
        title: "\(window.hourly ? "Hourly" : "Daily") \(metric == .tokens ? "processed tokens" : "cost")"
      )
      .id("chart")
      section("Totals") {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 14) {
          Figure(label: "Processed tokens", value: Format.tokens(merged.tokens), exact: Format.count(merged.tokens))
          Figure(label: "Cached input", value: Format.tokens(merged.totals.cached), exact: Format.count(merged.totals.cached))
          Figure(label: "Uncached input", value: Format.tokens(merged.totals.uncached), exact: Format.count(merged.totals.uncached))
          Figure(label: "Output", value: Format.tokens(merged.totals.output), exact: Format.count(merged.totals.output))
          Figure(label: "Cache savings", value: merged.savings.text)
        }
      }
      .id("totals")
      if merged.tokens > 0 { Shares(merged: merged, metric: metric).id("shares") }
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("Breakdown").font(.headline)
          Spacer()
          Picker("Breakdown", selection: $breakdown) {
            Text("Model").tag(Breakdown.model)
            Text(window.hourly ? "Hour" : "Day").tag(Breakdown.time)
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        if breakdown == .model {
          ModelTable(models: merged.models, metric: metric)
        } else {
          TimeTable(merged: merged, window: window)
        }
      }
      .id("models")
      if !store.hidden.isEmpty {
        Text("Some providers are hidden.").font(.footnote).foregroundStyle(.secondary)
      }
    }
    .onChange(of: store.anchor, initial: true) { if store.anchor == "time" { breakdown = .time } }
  }

  private func total(_ merged: MergedUsage, _ metric: Metric) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(metric == .tokens ? Format.tokens(merged.tokens) : merged.unpricedShare >= 1 ? "Unpriced" : Format.usd(merged.cost))
        .font(.system(size: 34, weight: .semibold)).monospacedDigit().textSelection(.enabled)
      Text("\(Format.count(merged.sessions)) session\(merged.sessions == 1 ? "" : "s")\(metric == .cost ? " · API estimate" : "")")
        .foregroundStyle(.secondary)
      if metric == .cost, merged.unpricedShare > 0 {
        Label("API estimate excludes \(Format.percent(merged.unpricedShare)) unpriced records.", systemImage: "info.circle")
          .font(.callout).foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }

  private func providers(_ merged: MergedUsage, _ metric: Metric) -> some View {
    let shown = merged.providers.filter { $0.tokens > 0 || $0.cost > 0 }
      .stableSorted { metric == .cost ? $0.cost > $1.cost : $0.tokens > $1.tokens }
    return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
      ForEach(shown, id: \.provider) { total in
        let unknown = total.cost == 0 && merged.models.filter { $0.provider == total.provider }.allSatisfy(\.isCostUnknown)
        let cost = unknown ? "Unpriced" : Format.usd(total.cost)
        GridRow {
          HStack(spacing: 8) {
            Circle().fill(total.provider.color).frame(width: 9, height: 9)
            AgentMark(driver: total.provider.driver, name: total.provider.label).frame(width: 16, height: 16)
            Text(total.provider.label)
          }
          Text("\(Format.count(total.sessions)) session\(total.sessions == 1 ? "" : "s")").foregroundStyle(.secondary)
          Text(metric == .cost ? cost : Format.tokens(total.tokens)).fontWeight(.medium).monospacedDigit()
            .gridColumnAlignment(.trailing)
          Text(
            metric == .cost
              ? "\(unknown ? "Unknown share" : "\(Format.percent(total.costShare)) of cost") · \(Format.tokens(total.tokens)) tokens"
              : "\(Format.percent(total.tokenShare)) of tokens · \(cost)"
          )
          .foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
        }
        .accessibilityElement(children: .combine)
      }
    }
  }

  private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title).font(.headline).accessibilityAddTraits(.isHeader)
      content()
    }
  }
}

/// A name over its value.
struct Figure: View {
  let label: String
  let value: String
  var exact: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).font(.callout).foregroundStyle(.secondary)
      Text(value).font(.title3.weight(.medium)).monospacedDigit().textSelection(.enabled)
    }
    .help(exact ?? "")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label).accessibilityValue(exact ?? value)
  }
}

/// How the tokens and the cost split by type and speed.
struct Shares: View {
  let merged: MergedUsage
  let metric: Metric

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      if metric == .tokens {
        let output = min(merged.totals.output, merged.totals.reasoning)
        ShareBar(
          title: "Tokens by type",
          parts: [
            ("Input", Double(merged.totals.uncached)), ("Cache read", Double(merged.totals.cached)),
            ("Cache write", Double(merged.totals.creation)), ("Thinking", Double(output)),
            (output > 0 ? "Other output" : "Output", Double(merged.totals.output - output)),
          ], format: { Format.tokens($0) })
      } else {
        ShareBar(
          title: "Cost by type",
          parts: [
            ("Input", merged.categoryCost.input), ("Cache read", merged.categoryCost.cacheRead),
            ("Cache write", merged.categoryCost.cacheWrite), ("Output", merged.categoryCost.output),
            ("Other", merged.unsplitCost >= 0.005 ? merged.unsplitCost : 0),
          ], format: Format.usd)
        if merged.fastCost + merged.ultrafastCost > 0 {
          ShareBar(
            title: "Cost by speed",
            parts: [("Standard", merged.standardCost), ("Fast", merged.fastCost), ("Ultrafast", merged.ultrafastCost)],
            note: "Premium \(Format.usd(merged.speedPremium))", format: Format.usd)
        }
      }
    }
  }
}

/// One bar split into named parts, with each part's value in the legend.
struct ShareBar: View {
  let title: String
  let parts: [(label: String, value: Double)]
  var note: String?
  let format: (Double) -> String

  var body: some View {
    let shown = parts.filter { $0.value > 0 }
    let total = shown.reduce(0) { $0 + $1.value }
    if total > 0 {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text(title).font(.headline).accessibilityAddTraits(.isHeader)
          Spacer()
          if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
        }
        GeometryReader { proxy in
          let width = proxy.size.width - CGFloat(shown.count - 1) * 2
          HStack(spacing: 2) {
            ForEach(shown.indices, id: \.self) { index in
              Rectangle().fill(shade(index, shown.count))
                .frame(width: max(2, width * shown[index].value / total))
                .help("\(shown[index].label): \(format(shown[index].value))")
            }
          }
        }
        .frame(height: 10).clipShape(.capsule).accessibilityHidden(true)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 6) {
          ForEach(shown.indices, id: \.self) { index in
            HStack(spacing: 6) {
              RoundedRectangle(cornerRadius: 2).fill(shade(index, shown.count)).frame(width: 9, height: 9)
              Text(shown[index].label).foregroundStyle(.secondary)
              Text(format(shown[index].value)).monospacedDigit()
            }
            .font(.callout)
            .help(Format.percent(shown[index].value / total))
            .accessibilityElement(children: .combine)
          }
        }
      }
    }
  }

  /// Steps of the text colour, darkest first, so the parts read in order without hues that mean providers.
  private func shade(_ index: Int, _ count: Int) -> Color {
    .primary.opacity(count == 1 ? 0.75 : 0.85 - Double(index) * 0.65 / Double(count - 1))
  }
}
