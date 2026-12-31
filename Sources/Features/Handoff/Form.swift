import Foundation
import O2Core
import T3Kit

/// What the person has chosen for one move, in the sheet or in an agent's card.
@Observable final class MoveForm: Identifiable {
  enum Load: Equatable {
    case loading
    case loaded([Target], scratch: Bool)
    case failed(String)
  }

  struct Machine: Identifiable, Equatable {
    var environmentId: String
    var label: String
    var reason: String?
    var canTake: Bool
    var isLinked: Bool
    var id: String { environmentId }
  }

  struct Clone: Equatable {
    var remote: String
    var path: String
    var subdirectory: String
    var title: String
  }

  /// What a choice of machine asks for, and what "Move" would do.
  struct Plan {
    var machine: Machine?
    /// This app's own connection to that machine, when it has one.
    var there: Server?
    var needsProject = false
    var candidates: [ProjectChoice] = []
    var project: ProjectChoice?
    /// The project the move lands in without a choice.
    var matched: ProjectChoice?
    var clone: Clone?
    var projectId: String?
    var canMove = false

    var needsLink: Bool { machine?.isLinked == false }
  }

  let thread: Ref
  let request: MoveRequest?
  var load = Load.loading
  var picked: String?
  var pickedProject: [String: String] = [:]
  var access = RuntimeMode.askFirst
  /// Nil takes the usual folder.
  var clonePath: String?

  init(thread: Ref, request: MoveRequest? = nil) {
    self.thread = thread
    self.request = request
  }

  func read(_ model: AppModel) async {
    guard let server = model.server(thread.server), server.status == .online, let connection = server.connection else {
      load = .failed("Not connected to \(model.server(thread.server)?.name ?? "this machine") right now.")
      return
    }
    do {
      // Each read asks every linked machine for a matching project.
      let answer = try await connection.call("threadHandoff.options", ["threadId": .string(thread.id)], limit: .seconds(60))
      load = .loaded((answer["options"]?.array ?? []).compactMap(Target.init), scratch: answer["scratch"]?.bool == true)
    } catch is CancellationError {
    } catch {
      load = .failed(error.localizedDescription)
    }
  }

  /// The linked machines, then those this app is connected to that have no link yet.
  func machines(_ model: AppModel) -> [Machine] {
    guard case .loaded(let targets, _) = load, let server = model.server(thread.server), HandoffStore.shared.linksOff[server.id] == nil else {
      return []
    }
    let linked = targets.map { Machine(environmentId: $0.id, label: $0.label, reason: $0.reason, canTake: $0.canTake, isLinked: true) }
    let others = model.servers.compactMap { other -> Machine? in
      guard other !== server, other.status == .online, HandoffStore.shared.offersLinks(other), let id = other.environmentId,
        id != server.environmentId, !targets.contains(where: { $0.id == id })
      else { return nil }
      return Machine(environmentId: id, label: other.name, reason: nil, canTake: true, isLinked: false)
    }
    return linked + others
  }

  func plan(_ model: AppModel) -> Plan {
    var plan = Plan()
    guard case .loaded(let targets, let scratch) = load, let server = model.server(thread.server) else { return plan }
    let machines = machines(model)
    let wanted = picked ?? request?.environmentId
    let unlinked = machines.first { !$0.isLinked && $0.environmentId == wanted }
    // A card starts on the agent's suggestion only; the sheet also takes the only machine that can.
    let target = unlinked != nil ? nil : request == nil ? Target.preselected(targets, preferred: picked) : Target.requested(targets, wanted: wanted)
    let machine = unlinked ?? target.flatMap { target in machines.first { $0.id == target.id } }
    guard let machine else { return plan }
    plan.machine = machine
    plan.there = model.servers.first { $0.environmentId == machine.environmentId }
    let suggested = machine.environmentId == request?.environmentId ? request?.projectId : nil
    plan.needsProject = suggested == nil && (target.map(\.needsProject) ?? !scratch)
    let there = (plan.there?.shell.projects ?? []).filter { !$0.isArchived }
      .map { ProjectChoice(id: $0.id, title: $0.title, path: $0.path, repository: $0.repository) }
    let projectId = model.server(thread.server)?.shell.threads[thread.id]?.projectId
    let source = server.project(projectId)
    let repository = source?.repository
    if plan.needsProject {
      let found = Target.projects(
        choices: target?.choices, there: there, repository: repository, picked: pickedProject[machine.environmentId])
      (plan.candidates, plan.project) = (found.candidates, found.chosen)
      // Offered when the other machine has no clone of the repository and this app can make one.
      if let source, let remote = source.remote, let other = plan.there, other.status == .online,
        !there.contains(where: { $0.repository == repository }), target?.choices == nil
      {
        let url = CloneFolder.withoutCredentials(remote)
        plan.clone = Clone(
          remote: url,
          path: clonePath
            ?? CloneFolder.destination(
              base: other.settings["addProjectBaseDirectory"]?.string, remote: url, likeGhq: other.settings["ghqCloneLayout"]?.bool == true),
          subdirectory: CloneFolder.subdirectory(root: source.repositoryRoot, workspace: source.path), title: source.title)
      }
    } else if let id = suggested ?? target?.projectId {
      plan.matched = there.first { $0.id == id }
    }
    plan.projectId = plan.project?.id ?? suggested
    plan.canMove =
      !plan.needsProject || plan.project != nil || (plan.clone?.path.trimmingCharacters(in: .whitespaces).isEmpty == false)
    return plan
  }

  /// The move as chosen now, or nil while something is left to choose.
  func move(_ model: AppModel) -> HandoffStore.Move? {
    let plan = plan(model)
    guard plan.canMove, let machine = plan.machine else { return nil }
    var move = HandoffStore.Move(
      thread: thread, environmentId: machine.environmentId, label: machine.label, projectId: plan.projectId, requestId: request?.id)
    if !machine.isLinked, let there = plan.there { move.link = (there.id, access) }
    if plan.projectId == nil, let clone = plan.clone, let there = plan.there {
      move.clone = (there.id, clone.remote, clone.path, clone.subdirectory, clone.title)
    }
    return move
  }
}
