import O2Core
import SwiftUI
import T3Kit

/// The steps under the palette's first page: where a new thread starts, and T3's ways of adding a project.
enum Step: Equatable {
  case thread
  case machine
  case source(Server.ID)
  case folder(Server.ID)
  case newProject(Server.ID)
  case repository(Server.ID, CloneSource)
  /// Where the clone of `url` goes.
  case destination(Server.ID, url: String)
  case cloning(Server.ID, project: String)

  var server: Server.ID? {
    switch self {
    case .thread, .machine: nil
    case .source(let id), .folder(let id), .newProject(let id), .repository(let id, _), .destination(let id, _), .cloning(let id, _): id
    }
  }

  /// The steps whose field holds a path and whose list is the folders there.
  var browses: Bool {
    switch self {
    case .folder, .destination: true
    default: false
    }
  }

  var title: String {
    switch self {
    case .thread: "New Thread In"
    case .machine, .source: "Add Project"
    case .folder: "Local Folder"
    case .newProject: "New Project"
    case .repository(_, let source): source.title
    case .destination: "Clone To"
    case .cloning: "Cloning"
    }
  }

  var prompt: String {
    switch self {
    case .thread: "Start a thread in…"
    case .machine: "Choose a machine"
    case .source: "Where is the project?"
    case .folder: "Enter a folder path"
    case .newProject: "Name the new project"
    case .repository(_, let source): source.kind == "url" ? "Enter Git clone URL" : "Enter \(source.title) repository (\(source.hint))"
    case .destination: "Enter the folder to clone into"
    case .cloning: ""
    }
  }

  /// What Return does, for the foot of the panel.
  var action: String {
    switch self {
    case .thread, .machine, .source, .folder: "Open"
    case .newProject: "Create"
    case .repository: "Continue"
    case .destination: "Choose"
    case .cloning: ""
    }
  }
}

extension Palette {
  var step: Step? { mode == .steps ? steps.last?.step : nil }

  /// Opens the next step and keeps what was typed for the way back.
  func push(_ next: Step, query start: String = "") {
    if !steps.isEmpty { steps[steps.count - 1].query = query } else { beforeSteps = mode == .everything ? query : nil }
    mode = .steps
    steps.append((next, ""))
    (query, selected, problem, entries, facts) = (start, nil, nil, [], next.server == steps.dropLast().last?.step.server ? facts : nil)
  }

  func back() {
    guard mode == .steps else { return }
    steps.removeLast()
    (selected, problem, entries, isBusy) = (nil, nil, [], false)
    if let last = steps.last { query = last.query } else if let beforeSteps {
      (mode, query) = (.everything, beforeSteps)
    } else {
      close()
    }
  }

  func addProject(_ model: AppModel) {
    let online = model.servers.filter { $0.status == .online }
    if online.count == 1 { push(.source(online[0].id)) } else if !online.isEmpty { push(.machine) }
  }

  // MARK: Lines

  func stepGroups(_ model: AppModel) -> [Group] {
    guard let step else { return [] }
    let server = model.server(step.server)
    let ranking = Ranking(term)
    func group(_ title: String, _ choices: [Choice]) -> [Group] { choices.isEmpty ? [] : [Group(title: title, choices: choices)] }
    func found(_ choices: [Choice]) -> [Choice] { choices.filter { ranking.score($0.title, more: [$0.detail]) != nil } }

    switch step {
    case .thread:
      let scored = model.projects.filter { !$0.isScratch }.compactMap { project in ranking.score(project.title, more: [project.path]).map { (project, $0) } }
      let sorted = ranking.isEmpty ? scored : scored.enumerated().sorted { ($0.element.1, -$0.offset) > ($1.element.1, -$1.offset) }.map(\.element)
      var others: [Choice] = []
      var choices = sorted.map { project($0.0, model) }
      // One row stands for every machine's home of such threads. It comes after the first project, which ↩ takes,
      // or first when it is where the person already is.
      if let scratch = Extensions.app.commands.first(where: { $0.id == "chat.newWithoutProject" && $0.isAvailable(model) }),
        ranking.score("No project", more: ["without project", "none"]) != nil {
        var choice = command(scratch, "No project", model)
        choice.mark = .icon(.noProject)
        var here = model.selectedThread?.projectRef
        if case .newThread(let project, _) = model.destination { here = project }
        choices.insert(choice, at: model.project(here)?.isScratch == true ? 0 : min(1, choices.count))
      }
      if model.servers.contains(where: { $0.status == .online }) {
        others.append(Choice(id: "add", title: "Add Project…", mark: .symbol("folder.badge.plus"), keepsOpen: true) { [weak self] in self?.addProject($0) })
      }
      return group("Projects", choices) + group("", found(others))

    case .machine:
      let machines = model.servers.filter { $0.status == .online }.map { server in
        Choice(id: "machine \(server.id)", title: server.name, detail: server.isThisMac ? "This Mac" : server.address, mark: .symbol(server.symbol), keepsOpen: true) { [weak self] _ in
          self?.push(.source(server.id))
        }
      }
      return group("Machines", found(machines))

    case .source:
      guard let server else { return [] }
      var choices: [Choice] = []
      func add(_ id: String, _ title: String, _ detail: String, _ symbol: String, _ run: @escaping (AppModel) -> Void) {
        choices.append(Choice(id: id, title: title, detail: detail, mark: .symbol(symbol), keepsOpen: true, run: run))
      }
      if facts?.newProjectsRoot != nil {
        add("new", "New Project", "Start a new Git repository from a name", "plus.square") { [weak self] _ in self?.push(.newProject(server.id)) }
      }
      add("folder", "Local Folder", "Browse a folder on disk", "folder") { [weak self] _ in
        self?.push(.folder(server.id), query: Paths.initial(server.settings["addProjectBaseDirectory"]?.string))
      }
      for source in facts?.sources ?? [.url] {
        let detail = source.kind == "url" ? "Clone from a remote URL" : source.isReady ? "Clone \(source.hint)" : source.problem ?? "Setup Required"
        add(source.kind, source.title, detail, source.kind == "url" ? "link" : "arrow.down.circle") { [weak self] model in
          if source.isReady { self?.push(.repository(server.id, source)) } else {
            self?.close()
            (model.settingsPane, model.destination) = ("source-control", .settings)
          }
        }
      }
      return group("", found(choices))

    case .folder:
      guard let server else { return [] }
      let leaf = Paths.leaf(query)
      let names = Paths.visible(entries, leaf: leaf)
      let exact = entries.contains(leaf)
      let path = Paths.resolved(leaf.isEmpty ? Paths.directory(query) : query)
      var submit = Choice(
        id: "submit", title: leaf.isEmpty ? "Add This Folder" : exact ? "Add “\(leaf)”" : "Create and Add “\(leaf)”", detail: path,
        mark: .symbol("folder.badge.plus"), shortcut: "⌘↩", keepsOpen: true
      ) { [weak self] model in Task { await self?.add(path, on: server, model) } }
      submit.isSubmit = true
      var folders = names.map { name in
        Choice(id: "dir \(name)", title: name, mark: .symbol("folder"), keepsOpen: true) { [weak self] _ in self?.browse(Paths.append(self?.query ?? "", name)) }
      }
      if leaf.isEmpty, let up = Paths.parent(query) {
        folders.insert(Choice(id: "up", title: "..", detail: "Enclosing folder", mark: .symbol("arrow.turn.left.up"), keepsOpen: true) { [weak self] _ in self?.browse(up) }, at: 0)
      }
      var out = leaf.isEmpty ? group("", [submit]) + group("Folders", folders) : group("Folders", folders) + group("", [submit])
      if server.isThisMac {
        out += group("", [Choice(id: "finder", title: "Choose in Finder…", mark: .symbol("macwindow")) { $0.isAddingProject = true }])
      }
      return out

    case .newProject:
      guard let server, !term.isEmpty else { return [] }
      let name = term
      return group("", [Choice(id: "submit", title: "Create “\(name)”", detail: facts?.newProjectsRoot ?? "", mark: .symbol("plus.square"), keepsOpen: true) { [weak self] model in
        Task { await self?.create(name, on: server, model) }
      }])

    case .repository(_, let source):
      guard let server, !term.isEmpty else { return [] }
      let input = term
      return group("", [Choice(id: "submit", title: "Continue", detail: source.kind == "url" ? Clone.url(input) : input, mark: .symbol("arrow.right.circle"), keepsOpen: true) { [weak self] _ in
        Task { await self?.look(up: input, source: source, on: server) }
      }])

    case .destination(_, let url):
      guard let server else { return [] }
      let path = Paths.resolved(query)
      var submit = Choice(id: "submit", title: "Clone Here", detail: path, mark: .symbol("arrow.down.circle"), shortcut: "⌘↩", keepsOpen: true) { [weak self] model in
        Task { await self?.clone(url, to: path, on: server, model) }
      }
      submit.isSubmit = true
      var folders = Paths.visible(entries, leaf: "").map { name in
        Choice(id: "dir \(name)", title: name, mark: .symbol("folder"), keepsOpen: true) { [weak self] _ in
          guard let self else { return }
          browse(Clone.entering(name, from: query, leaf: Paths.leaf(query)))
        }
      }
      if let up = Paths.parent(Paths.directory(query)) {
        let last = Paths.leaf(query)
        folders.insert(Choice(id: "up", title: "..", detail: "Enclosing folder", mark: .symbol("arrow.turn.left.up"), keepsOpen: true) { [weak self] _ in
          self?.browse(Clone.destination(up, last))
        }, at: 0)
      }
      return group("", [submit]) + group("Select Where to Clone", folders)

    case .cloning(_, let project):
      guard let server, clone?.project == project, clone?.failed == true else { return [] }
      return group("", [Choice(id: "submit", title: "Try Again", mark: .symbol("arrow.clockwise"), keepsOpen: true) { [weak self] model in
        Task { await self?.retry(project, on: server, model) }
      }])
    }
  }

  private func browse(_ path: String) { (query, selected, problem) = (path, nil, nil) }

  // MARK: Asking the machine

  /// What the step needs from its machine. The palette asks again as the folder changes.
  func load(_ model: AppModel) async {
    guard let step, let server = model.server(step.server), let connection = server.connection else { return }
    if case .source = step, facts == nil {
      let config = try? await connection.call("server.getConfig", [:], limit: .seconds(20))
      guard !Task.isCancelled else { return }
      facts = (config?["newProjectsRoot"]?.string, [.url])
      let discovery = try? await connection.call("server.discoverSourceControl", [:], limit: .seconds(30))
      guard !Task.isCancelled, let discovery else { return }
      facts?.sources = CloneSource.list(discovery: discovery, offered: server.settings["offeredSourceControlProviders"])
    }
    guard step.browses else { return }
    let directory = Paths.directory(query)
    guard Paths.endsInSeparator(directory) else { entries = []; return }
    do {
      let reply = try await connection.call("filesystem.browse", ["partialPath": .string(directory)], limit: .seconds(20))
      guard !Task.isCancelled else { return }
      (entries, problem) = ((reply["entries"]?.array ?? []).compactMap { $0["name"]?.string }, nil)
    } catch {
      // A clone may go into folders that do not exist yet.
      if !Task.isCancelled { (entries, problem) = ([], step == .folder(server.id) ? error.localizedDescription : nil) }
    }
  }

  /// Runs a request for the step in view, and drops its answer if the person has moved on.
  private func ask(_ work: () async throws -> Void) async {
    guard !isBusy else { return }
    (isBusy, problem) = (true, nil)
    let asked = steps.count
    do { try await work() } catch {
      if mode == .steps, steps.count == asked { problem = error.localizedDescription }
    }
    isBusy = false
  }

  private func add(_ path: String, on server: Server, _ model: AppModel) async {
    if let existing = server.shell.projects.first(where: { Paths.same($0.path, path) }) {
      close()
      if existing.isArchived {
        var request = Command.addProject(title: existing.title, path: existing.path)
        request.payload = ["type": "project.update", "commandId": request.payload["commandId"] ?? "", "projectId": .string(existing.id), "archived": false]
        await model.deliver(request, to: server)
      }
      return open(existing.ref, model)
    }
    await ask {
      var request = Command.addProject(title: Paths.title(path), path: path)
      if case .object(var fields) = request.payload {
        fields["createWorkspaceRootIfMissing"] = true
        request.payload = .object(fields)
      }
      let id = request.payload["projectId"]?.string ?? ""
      _ = try await server.deliver(request)
      close()
      model.newThread(in: Ref(server: server.id, id: id))
    }
  }

  private func create(_ name: String, on server: Server, _ model: AppModel) async {
    await ask {
      guard let connection = server.connection else { return }
      let reply = try await connection.call("projects.createNew", ["name": .string(name)], limit: .seconds(60))
      guard let id = reply["projectId"]?.string else { return }
      close()
      model.newThread(in: Ref(server: server.id, id: id))
    }
  }

  private func look(up input: String, source: CloneSource, on server: Server) async {
    let ghq = server.settings["ghqCloneLayout"]?.bool == true
    let base = Paths.initial(server.settings["addProjectBaseDirectory"]?.string)
    func next(_ url: String, _ repository: String?) {
      let folder = Clone.folder(url, ghq: ghq, repository: repository)
      push(.destination(server.id, url: url), query: Clone.destination(base, folder))
    }
    if source.kind == "url" { return next(Clone.url(input), nil) }
    if input.hasSuffix("/") { return problem = "Enter the full owner/repository name." }
    await ask {
      guard let connection = server.connection else { return }
      let asked = steps.count
      let reply = try await connection.call("sourceControl.lookupRepository", ["provider": .string(source.kind), "repository": .string(input)], limit: .seconds(60))
      // GitHub clones over HTTPS and the others over SSH, as T3 defaults.
      guard mode == .steps, steps.count == asked, let url = reply[source.kind == "github" ? "url" : "sshUrl"]?.string else { return }
      next(url, reply["nameWithOwner"]?.string)
    }
  }

  private func clone(_ url: String, to path: String, on server: Server, _ model: AppModel) async {
    await ask {
      guard let connection = server.connection else { return }
      let id = UUID().uuidString.lowercased()
      _ = try await connection.call(
        "projectClone.start",
        ["projectId": .string(id), "title": .string(Paths.title(path)), "createdAt": .date(.now), "remoteUrl": .string(url), "destinationPath": .string(path)],
        limit: .seconds(60))
      self.clone = Cloning(project: id)
      push(.cloning(server.id, project: id))
      follow(id, on: server, model)
    }
  }

  private func retry(_ project: String, on server: Server, _ model: AppModel) async {
    await ask {
      _ = try await server.connection?.call("projectClone.retry", ["projectId": .string(project)], limit: .seconds(60))
      self.clone = Cloning(project: project)
      follow(project, on: server, model)
    }
  }

  /// Goes on while the palette is closed, so that a failure is still said.
  private func follow(_ project: String, on server: Server, _ model: AppModel) {
    following?.cancel()
    following = Task { [weak self] in
      guard let connection = server.connection else { return }
      do {
        try await connection.stream("subscribeProjectClones", [:]) { batch in
          guard let self, let snapshot = batch.flatMap({ $0.array ?? [$0] }).last(where: { $0["projectId"]?.string == project }) else { return }
          let update = Cloning(snapshot, project: project)
          let isInView = self.step == .cloning(server.id, project: project)
          self.clone = update
          switch snapshot["phase"]?.string {
          case "done":
            if isInView {
              self.close()
              model.newThread(in: Ref(server: server.id, id: project))
            }
          case "failed": if !isInView { model.problem = "The clone failed. \(update.text)" }
          case "cancelled": break
          default: return
          }
          throw CancellationError()
        }
      } catch {
        if !(error is CancellationError), !Task.isCancelled { self?.clone = Cloning(project: project, text: error.localizedDescription, failed: true) }
      }
    }
  }

  // MARK: Opening a project

  /// As in T3: the thread last written in, or a new one.
  func open(_ project: Ref, _ model: AppModel) {
    let repository = model.project(project)?.repository
    let family = repository == nil ? [project] : model.projects.filter { $0.repository == repository }.map(\.ref)
    let now = Date.now
    let latest = model.servers.flatMap(\.shell.listed)
      .filter { family.contains($0.projectRef) && !$0.isChild && !$0.isSettled && !$0.isArchived && $0.departure?.state != .departed && ($0.snoozedUntil ?? now) <= now }
      .max { $0.lastMessageAt < $1.lastMessageAt }
    if let latest { model.destination = .thread(latest.ref) } else { model.newThread(in: project) }
  }
}

/// How far a clone has come.
struct Cloning: Equatable {
  let project: String
  var text = "Connecting…"
  var percent: Double?
  var failed = false
}

extension Cloning {
  init(_ snapshot: JSON, project: String) {
    self.init(project: project)
    failed = snapshot["phase"]?.string == "failed"
    percent = snapshot["percent"]?.number
    let stages = ["connecting": "Connecting…", "counting": "Counting objects…", "receiving": "Receiving objects…", "resolving": "Resolving changes…", "checkout": "Checking out files…"]
    text = snapshot["error"]?.string ?? snapshot["stage"]?.string.flatMap { stages[$0] } ?? snapshot["detail"]?.string ?? "Cloning…"
  }
}
