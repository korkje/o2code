import O2Core
import SwiftUI
import T3Kit

/// The usage page: tokens, cost and limits.
package enum UsageFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.page(.usage) { UsagePage() }
    app.detailRows.append(DetailRow("usage.limits", in: .usage, order: 10, item: .usage) { CardRow(thread: $0).id($0.ref) })
    let onPage = { (model: AppModel) in model.destination == .page(.usage) }
    // T3's keys for these are bare letters, which its key settings give and a menu must not take.
    app.commands += Metric.allCases.map { metric in
      AppCommand(
        "usage.\(metric.rawValue)", "Show \(metric.label)", symbol: metric == .limits ? "gauge.with.dots.needle.33percent" : "chart.bar.xaxis",
        menu: .view, group: 40, isAvailable: onPage
      ) { _ in UsageStore.shared.metric = metric }
    }
    let keys: [Period: AppCommand.Shortcut] = [
      .day: .init("1", [.command, .shift]), .week: .init("2", [.command, .shift]),
      .month: .init("3", [.command, .option]), .quarter: .init("4", [.command, .option]),
    ]
    app.commands += Period.allCases.map { period in
      AppCommand(
        "usage.period.\(period.name)", period == .day ? "Usage for the Past 24 Hours" : "Usage for \(period.rawValue) Days", menu: .view,
        group: 41, shortcut: keys[period], isAvailable: { onPage($0) && UsageStore.shared.metric != .limits }
      ) { _ in UsageStore.shared.period = period }
    }
    app.studioSteps.merge(StudioSteps.all) { $1 }
  }
}
