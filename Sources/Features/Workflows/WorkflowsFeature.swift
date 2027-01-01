import Foundation
import O2Core
import SwiftUI
import T3Kit

/// Workflows and scheduled tasks.
package enum WorkflowsFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.page(.workflows) { WorkflowsPage() }
    app.detailRows.append(DetailRow("workflows", in: .automations, order: 10, item: .automations) { CardRow(thread: $0).id($0.ref) })
    app.commands += [
      AppCommand("workflows.open", "Open Workflows", symbol: Page.workflows.symbol, menu: .go, group: 30) { model in
        PageState.shared.section = .runs
        model.destination = .page(.workflows)
      },
      AppCommand("scheduledTasks.open", "Scheduled Tasks", symbol: "clock.arrow.circlepath", menu: .go, group: 30) { model in
        PageState.shared.section = .schedules
        model.destination = .page(.workflows)
      },
      AppCommand(
        "scheduledTasks.new", "New Scheduled Task…", symbol: "plus", menu: .go, group: 30,
        isAvailable: { model in model.servers.contains { $0.status == .online } }
      ) { model in
        Automations.shared.follow(model)
        if let server = PageState.shared.server(model), server.status == .online { PageState.shared.edit(nil, on: server, model: model) }
      },
    ]
    app.linkHandlers.append { link, model in
      guard let (environment, run) = RunLink.read(link),
        let server = model.servers.first(where: { $0.environmentId == environment })
      else { return false }
      PageState.shared.show(run: run, on: server.id, model: model)
      return true
    }
    addStudioSteps(to: &app)
  }
}

/// The links to runs that messages carry, `/workflows?env=…&run=…`
/// (packages/shared/src/workflowRunLinks.ts).
enum RunLink {
  static func read(_ link: URL) -> (environment: String, run: String)? {
    guard link.scheme == nil, link.host() == nil, let parts = URLComponents(url: link, resolvingAgainstBaseURL: false), parts.path == "/workflows"
    else { return nil }
    let value = { (name: String) in parts.queryItems?.first { $0.name == name }?.value }
    guard let environment = value("env"), let run = value("run"), !environment.isEmpty, !run.isEmpty else { return nil }
    return (environment, run)
  }
}
