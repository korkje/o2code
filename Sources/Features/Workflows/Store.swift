import Foundation
import O2Core
import Observation
import T3Kit

/// How far one server has come with one of the two lists.
enum Phase: Equatable {
  case loading
  case ready
  /// Workflows are a Labs feature, turned off unless someone turns them on.
  case off
  /// The server is too old to know the calls.
  case unsupported
  case failed(String)
}

/// Whether a server's settings say workflows are on.
enum WorkflowsSetting: Equatable {
  /// The settings have not arrived yet.
  case unknown
  case on, off
  /// The server is too old to have the setting.
  case missing

  init(known: Bool, settings: JSON) {
    self = !known ? .unknown : settings["workflowsEnabled"]?.bool.map { $0 ? .on : .off } ?? .missing
  }
}

/// What one server says about workflows and scheduled tasks, followed over its connection.
@Observable final class Feed {
  let serverId: Server.ID
  private(set) var workflows = Phase.loading
  private(set) var snapshot = RunsSnapshot()
  /// Goes up with every change, for what is read apart from the list.
  private(set) var revision = 0
  private(set) var schedules = Phase.loading
  private(set) var tasks: [ScheduledTask] = []
  private(set) var timeZone: String?
  private(set) var abilities = ScheduleAbilities()
  /// This Mac's session on the server, which tells its own answers from other people's.
  private(set) var sessionId: String?

  @ObservationIgnored private var connection: ObjectIdentifier?
  @ObservationIgnored private var setting: WorkflowsSetting?
  @ObservationIgnored private var runsTask: Task<Void, Never>?
  @ObservationIgnored private var tasksTask: Task<Void, Never>?

  init(serverId: Server.ID) { self.serverId = serverId }

  /// Starts, or starts again after a new connection or a change of the setting.
  func follow(_ server: Server) {
    guard let live = server.connection, server.status == .online else { return }
    if connection != ObjectIdentifier(live) {
      connection = ObjectIdentifier(live)
      setting = nil
      followTasks(live)
      Task { [weak self] in
        if let id = await live.sessionId() { self?.sessionId = id }
      }
    }
    abilities = ScheduleAbilities(server.capabilities)
    let now = WorkflowsSetting(known: server.environmentId != nil, settings: server.settings)
    guard now != setting else { return }
    setting = now
    runsTask?.cancel()
    switch now {
    case .unknown: workflows = .loading
    case .on: followRuns(live)
    case .off, .missing:
      workflows = now == .off ? .off : .unsupported
      snapshot = RunsSnapshot()
      revision += 1
    }
  }

  func retry(_ server: Server) {
    connection = nil
    if case .failed = workflows { workflows = .loading }
    if case .failed = schedules { schedules = .loading }
    follow(server)
  }

  private func followRuns(_ connection: Connection) {
    if workflows != .ready { workflows = .loading }
    runsTask = Task { [weak self] in
      do {
        // Changes only: the whole list comes first, and what moved after that.
        try await connection.stream("workflows.subscribe", ["changes": true]) { updates in
          guard let self else { return }
          for update in updates { self.snapshot.apply(update) }
          self.workflows = .ready
          self.revision += 1
        }
        self?.ended(\.workflows)
      } catch { self?.ended(\.workflows, error) }
    }
  }

  private func followTasks(_ connection: Connection) {
    tasksTask?.cancel()
    if schedules != .ready { schedules = .loading }
    tasksTask = Task { [weak self] in
      do {
        try await connection.stream("scheduledTasks.subscribe", [:]) { values in
          guard let self, let value = values.last else { return }
          self.tasks = (value["tasks"]?.array ?? []).compactMap(ScheduledTask.init)
          self.timeZone = value["timeZone"]?.string
          self.schedules = .ready
        }
        self?.ended(\.schedules)
      } catch { self?.ended(\.schedules, error) }
    }
  }

  private func ended(_ phase: ReferenceWritableKeyPath<Feed, Phase>, _ error: Error? = nil) {
    if Task.isCancelled || error is CancellationError { return }
    // A lost connection keeps what was last known; its successor starts again.
    if case ConnectionError.closed? = error as? ConnectionError { return }
    let message = error?.localizedDescription ?? "The server ended the list."
    self[keyPath: phase] = message.contains("Unknown request tag") ? .unsupported : .failed(message)
  }
}

struct Offline: LocalizedError {
  let name: String
  var errorDescription: String? { "Not connected to \(name) right now. Nothing was sent." }
}

/// The lists of every server, and the changes a person makes to them.
final class Automations {
  static let shared = Automations()
  private var feeds: [Server.ID: Feed] = [:]

  func feed(_ id: Server.ID) -> Feed {
    if let feed = feeds[id] { return feed }
    let feed = Feed(serverId: id)
    feeds[id] = feed
    return feed
  }

  func follow(_ model: AppModel) {
    for server in model.servers { feed(server.id).follow(server) }
  }

  /// Changes when a server needs to be followed again.
  static func followKey(_ model: AppModel) -> [String] {
    model.servers.map { server in
      let live = server.status == .online ? server.connection.map { "\(ObjectIdentifier($0).hashValue)" } ?? "" : ""
      return "\(server.id) \(live) \(WorkflowsSetting(known: server.environmentId != nil, settings: server.settings))"
    }
  }

  // MARK: Changing

  /// A change that must reach the server it was made for. `failure` says what did not happen.
  @discardableResult func call(
    _ method: String, _ payload: JSON, on server: Server, model: AppModel, failure: String
  ) async -> JSON? {
    do {
      guard let connection = server.connection, server.status == .online else { throw Offline(name: server.name) }
      return try await connection.call(method, payload, limit: .seconds(30))
    } catch is CancellationError {
      return nil
    } catch ConnectionError.closed {
      model.problem = "\(failure). The connection to \(server.name) was lost, so it may or may not have happened."
    } catch {
      model.problem = "\(failure). \(error.localizedDescription)"
    }
    return nil
  }

  func answer(_ question: WorkflowQuestion, choice: String, reason: String, on server: Server, model: AppModel) async -> Bool {
    var input: [String: JSON] = ["runId": .string(question.runId), "name": .string(question.name), "choice": .string(choice)]
    let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    if !reason.isEmpty { input["reason"] = .string(reason) }
    return await call("workflows.answer", .object(input), on: server, model: model, failure: "Could not answer the question") != nil
  }

  func resume(_ runId: String, on server: Server, model: AppModel) async {
    await call("workflows.resume", ["runId": .string(runId)], on: server, model: model, failure: "Could not resume the run")
  }

  func cancel(_ runId: String, on server: Server, model: AppModel) async {
    await call("workflows.cancel", ["runId": .string(runId)], on: server, model: model, failure: "Could not cancel the run")
  }

  func turnOnWorkflows(on server: Server, model: AppModel) async {
    await call(
      "server.updateSettings", ["patch": ["workflowsEnabled": true]], on: server, model: model, failure: "Could not turn workflows on")
  }

  func setEnabled(_ task: ScheduledTask, _ enabled: Bool, on server: Server, model: AppModel) async {
    await call(
      "scheduledTasks.setEnabled", ["id": .string(task.id), "enabled": .bool(enabled)], on: server, model: model,
      failure: "Could not update the scheduled task")
  }

  func runNow(_ task: ScheduledTask, on server: Server, model: AppModel) async {
    await call("scheduledTasks.runNow", ["id": .string(task.id)], on: server, model: model, failure: "Could not run the scheduled task")
  }

  func delete(_ task: ScheduledTask, on server: Server, model: AppModel) async {
    await call("scheduledTasks.delete", ["id": .string(task.id)], on: server, model: model, failure: "Could not delete the scheduled task")
  }

  func rotateWebhook(_ task: ScheduledTask, on server: Server, model: AppModel) async {
    await call(
      "scheduledTasks.rotateWebhookToken", ["id": .string(task.id)], on: server, model: model, failure: "Could not rotate the webhook URL")
  }
}
