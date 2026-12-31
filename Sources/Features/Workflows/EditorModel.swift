import Foundation
import O2Core
import Observation
import T3Kit

/// The task form in the sheet, and saving it.
@Observable final class EditorModel {
  private(set) var serverId: Server.ID
  /// The task as the form opened on it. Nil for a new one.
  let task: ScheduledTask?
  var draft: TaskDraft
  var error: DraftError?
  private(set) var isSaving = false
  private(set) var refs: [(name: String, isDefault: Bool)] = []
  private(set) var localBranches: [String] = []
  /// Tried to save the sheet. It closes when this turns true.
  private(set) var isDone = false

  init(server: Server, task: ScheduledTask?, template: ScheduleTemplate? = nil, model: AppModel) {
    serverId = server.id
    self.task = task
    if let task {
      draft = TaskDraft(task)
    } else {
      draft = TaskDraft()
      draft.projectId = model.projects.first { $0.serverId == server.id }?.id ?? ""
      if let template {
        draft.title = template.title
        draft.prompt = template.prompt
        let shape = TaskDraft(ScheduledTask(id: "", schedule: template.schedule))
        (draft.kind, draft.timeOfDay, draft.intervalMinutes, draft.weekdays) = (shape.kind, shape.timeOfDay, shape.intervalMinutes, shape.weekdays)
      }
    }
  }

  /// The task as the server has it now.
  func saved(on feed: Feed) -> ScheduledTask? { draft.editingId.flatMap { id in feed.tasks.first { $0.id == id } } }

  /// The model a new thread would start on. A saved choice whose agent is gone gives way to the default.
  func effectiveModel(on server: Server) -> ModelChoice? {
    if let choice = draft.model, server.agents.contains(where: { $0.id == choice.agentId && $0.isReady }) { return choice }
    let hidden = (server.settings["providerModelPreferences"]?.object ?? [:]).mapValues {
      Set(($0["hiddenModels"]?.array ?? []).compactMap(\.string))
    }
    let configured = server.settings["defaultModelSelection"]
    return TaskDraft.defaultModel(
      agents: server.agents, project: server.project(draft.projectId)?.defaultModel,
      configured: configured?["instanceId"]?.string.flatMap { agent in
        configured?["model"]?.string.map { ModelChoice(agentId: agent, model: $0) }
      }, hidden: hidden)
  }

  /// Another server has other projects, models and checkouts.
  func move(to server: Server, model: AppModel) {
    serverId = server.id
    draft.unbindThread()
    draft.projectId = model.projects.first { $0.serverId == server.id }?.id ?? ""
    draft.model = nil
    (draft.baseRef, draft.startFromOrigin, draft.existingWorktreePath) = ("", true, "")
    (refs, localBranches) = ([], [])
  }

  func loadBranches(on server: Server) async {
    (refs, localBranches) = ([], [])
    guard let path = server.project(draft.projectId)?.path, let connection = server.connection else { return }
    let result = try? await connection.call("vcs.listRefs", ["cwd": .string(path), "limit": 100], limit: .seconds(20))
    let found = result?["refs"]?.array ?? []
    refs = found.compactMap { ref in ref["name"]?.string.map { ($0, ref["isDefault"]?.bool == true) } }
    localBranches = found.filter { $0["isRemote"]?.bool != true }.compactMap { $0["name"]?.string }
  }

  func save(on server: Server, feed: Feed) async {
    guard !isSaving else { return }
    var draft = draft
    draft.model = effectiveModel(on: server)
    let saved = saved(on: feed)
    if draft.editingId != nil, saved == nil {
      error = DraftError(title: "Could not save", text: "This scheduled task no longer exists.")
      return
    }
    let input = draft.input(saved: saved, openedWebhook: task?.schedule.isWebhook == true, abilities: feed.abilities, baseRefs: refs)
    guard case .success(let payload) = input else {
      if case .failure(let failure) = input { error = failure }
      return
    }
    guard server.status == .online, let connection = server.connection else {
      error = DraftError(title: "Could not save", text: "Reconnect \(server.name) before saving.")
      return
    }
    isSaving = true
    defer { isSaving = false }
    do {
      _ = try await connection.call("scheduledTasks.upsert", payload, limit: .seconds(30))
      (error, isDone) = (nil, true)
    } catch ConnectionError.rejected(let cause) {
      error = DraftError(title: "Could not save scheduled task", text: ConnectionError.rejected(cause).localizedDescription)
    } catch {
      // It may have been saved; saving a new task again could make a second one.
      self.error = DraftError(
        title: "Could not confirm the save", text: "\(error.localizedDescription) Check the list before you save it again.")
    }
  }
}
