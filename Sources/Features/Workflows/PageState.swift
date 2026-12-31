import Foundation
import O2Core
import Observation
import T3Kit

/// What the workflows page shows, apart from the view so commands and links can set it.
@Observable final class PageState {
  static let shared = PageState()

  enum Section: String, CaseIterable {
    case runs, workflows, schedules

    var title: String {
      switch self {
      case .runs: "Runs"
      case .workflows: "Workflows"
      case .schedules: "Scheduled Tasks"
      }
    }
  }

  enum Sheet: Identifiable {
    case start(StartModel)
    case editor(EditorModel)
    case deliveries(DeliveriesModel)

    var id: ObjectIdentifier {
      switch self {
      case .start(let model): ObjectIdentifier(model)
      case .editor(let model): ObjectIdentifier(model)
      case .deliveries(let model): ObjectIdentifier(model)
      }
    }
  }

  var section = Section.runs
  /// The picked server. Nil follows the first that is online.
  var serverId: Server.ID?
  /// Scheduled tasks of every server, as T3 lists them.
  var allServers = true
  var runId: String?
  /// Nil opens on what waits on a person, else what runs.
  var tab: RunTab?
  /// Show the runs of one workflow only.
  var workflow: String?
  var filter = ""
  var showSkipped = false
  var sheet: Sheet?
  var deleting: (server: Server.ID, task: ScheduledTask)?
  var stopping: (server: Server.ID, run: WorkflowRun)?

  func server(_ model: AppModel) -> Server? {
    model.server(serverId)
      ?? model.servers.first { $0.status == .online && Automations.shared.feed($0.id).workflows == .ready }
      ?? model.servers.first { $0.status == .online } ?? model.servers.first
  }

  /// Opens the page on one run, from a link or the details card.
  func show(run: String, on server: Server.ID, model: AppModel) {
    (section, serverId, runId, tab, workflow, filter) = (.runs, server, run, .all, nil, "")
    model.destination = .page(.workflows)
  }

  func edit(_ task: ScheduledTask?, on server: Server, model: AppModel, template: ScheduleTemplate? = nil) {
    section = .schedules
    model.destination = .page(.workflows)
    sheet = .editor(EditorModel(server: server, task: task, template: template, model: model))
  }
}
