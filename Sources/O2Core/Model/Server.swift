import AppKit
import Observation
import T3Kit

/// A thread or project on one of the connected servers.
nonisolated package struct Ref: Hashable, Sendable {
  package var server: Server.ID
  package var id: String
  package init(server: Server.ID, id: String) {
    self.server = server
    self.id = id
  }

  /// As text for the settings of the app, and back.
  package var saved: String { server + "\n" + id }
  init?(saved: String) {
    guard let split = saved.firstIndex(of: "\n") else { return nil }
    self.init(server: String(saved[..<split]), id: String(saved[saved.index(after: split)...]))
  }
}

extension ThreadSummary {
  package var ref: Ref { Ref(server: serverId, id: id) }
  package var projectRef: Ref { Ref(server: serverId, id: projectId) }
}

extension Project {
  package var ref: Ref { Ref(server: serverId, id: id) }
}

/// The connection to one T3 server, and what the app knows about it.
@Observable package final class Server: Identifiable {
  package enum Status: Equatable {
    case connecting
    case online
    /// Trying again by itself.
    case offline(String)
  }

  package let id: String
  package let session: Session
  package var isThisMac: Bool
  /// What the person calls the machine, or else its own name.
  package var name: String { nickname ?? ownName }
  package private(set) var ownName: String
  package private(set) var nickname: String?
  /// The kind of machine it says it is, by T3's names.
  private var kind: String?
  package var symbol: String {
    switch kind {
    case "laptop": "laptopcomputer"
    case "mac-mini": "macmini"
    case "mac-studio": "macstudio"
    case "server", "linux": "server.rack"
    case "cloud": "cloud"
    default: "desktopcomputer"
    }
  }
  /// The same for every address that leads to this server.
  package private(set) var environmentId: String?
  package private(set) var status = Status.connecting
  package private(set) var shell: Shell
  package private(set) var agents: [Agent] = []
  /// The agents as the server reports them, with their versions.
  package private(set) var providers: [JSON] = []
  /// Editors installed on the server's machine, in the server's order.
  package var editors: [String] { knownEditors + (isThisMac ? ownEditors : []) }
  private var knownEditors: [String] = []
  private var ownEditors: [String] = []
  /// The settings the server keeps, by T3's names. Values it leaves out are the defaults.
  package private(set) var settings: JSON = [:]
  /// Until they arrive, nothing is known about what the person chose.
  package private(set) var hasSettings = false
  /// What this version of T3 can do. Null until it is known.
  package private(set) var capabilities = JSON.null
  private var scratchRoot: String?
  /// The version of T3 Code it runs, once it has said so.
  package private(set) var version: String?
  /// The shortcuts set in T3 Code. Empty until they arrive.
  package private(set) var keyRules = KeyRules()
  package private(set) var connection: Connection?
  /// Images found in projects without a chosen icon, by project.
  package private(set) var images: [String: NSImage] = [:]

  /// Terminals in which something runs, by thread.
  package private(set) var runningTerminals: [String: Set<String>] = [:]
  /// What its machine is short of.
  package private(set) var pressure: HostPressure?

  @ObservationIgnored package var onConnection: (Server) -> Void = { _ in }
  @ObservationIgnored package var onShell: (Server) -> Void = { _ in }
  @ObservationIgnored package var onIdentity: (Server) -> Void = { _ in }
  private var loop: Task<Void, Never>?
  /// The projects whose image was asked for, with the connection it was asked over.
  @ObservationIgnored private var imagesAsked: (connection: ObjectIdentifier, projects: [String: String])?

  package init(_ saved: SavedServer) {
    id = saved.session.server.base.absoluteString
    session = saved.session
    isThisMac = saved.isThisMac
    ownName = saved.name
    nickname = saved.nickname
    shell = Shell(serverId: id)
  }

  package var saved: SavedServer { SavedServer(session: session, name: ownName, isThisMac: isThisMac, nickname: nickname) }
  /// An empty name brings back the machine's own.
  func rename(to name: String) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    nickname = name.isEmpty || name == ownName ? nil : name
  }
  package var address: String { session.server.base.host() ?? id }

  package func connect() {
    loop = Task { [weak self, session] in
      var delay = 0.5
      while !Task.isCancelled {
        let connection = Connection(session: session)
        connection.open()
        guard let self else { return connection.close() }
        self.connection = connection
        self.onConnection(self)
        let config = Task { try? await self.followConfig(connection) }
        let terminals = Task { try? await self.followTerminals(connection) }
        do {
          // The shell of a lost connection stays on screen; its successor starts from a new snapshot.
          var shell = Shell(serverId: self.id)
          try await connection.stream(Shell.method, Shell.request) { items in
            shell.scratchRoot = self.scratchRoot
            for item in items { shell.apply(item) }
            guard shell.isLoaded, !Task.isCancelled else { return }
            self.shell = shell
            self.status = .online
            self.loadImages(over: connection)
            self.onShell(self)
            delay = 0.5
          }
          if !Task.isCancelled { self.status = .offline("The server ended the connection.") }
        } catch {
          if !Task.isCancelled { self.status = .offline(error.localizedDescription) }
        }
        config.cancel()
        terminals.cancel()
        connection.close()
        if Task.isCancelled { return }
        try? await Task.sleep(for: .seconds(delay))
        delay = min(delay * 2, 10)
      }
    }
  }

  /// Tries again now instead of when the wait is over.
  package func reconnect() {
    loop?.cancel()
    connection?.close()
    connection = nil
    connect()
  }

  package func close() {
    loop?.cancel()
    connection?.close()
    connection = nil
    status = .offline("Disconnected")
  }

  private func followConfig(_ connection: Connection) async throws {
    try await connection.stream("subscribeServerConfig", ["hostPressure": true]) { events in
      for event in events {
        if let config = event["config"] {
          agents = Agent.list(config["providers"])
          providers = config["providers"]?.array ?? []
          knownEditors = (config["availableEditors"]?.array ?? []).compactMap(\.string)
          ownEditors = Editors.own
          ownName = config["environment"]?["label"]?.string ?? ownName
          environmentId = config["environment"]?["environmentId"]?.string
          kind = config["environment"]?["machine"]?.string
          version = config["environment"]?["serverVersion"]?.string
          capabilities = config["environment"]?["capabilities"] ?? [:]
          scratchRoot = config["scratchWorkspaceRoot"]?.string
          // The list of projects can come before this.
          if shell.scratchRoot != scratchRoot { shell.scratchRoot = scratchRoot }
          settings = config["settings"] ?? [:]
          hasSettings = config["settings"] != nil
          keyRules = KeyRules(config["keybindings"])
          pressure = config["hostPressure"].flatMap(HostPressure.init)
          onIdentity(self)
          continue
        }
        guard let payload = event["payload"] else { continue }
        if let providers = payload["providers"] { (agents, self.providers) = (Agent.list(providers), providers.array ?? []) }
        if let rules = payload["keybindings"] { keyRules = KeyRules(rules) }
        if let settings = payload["settings"] { self.settings = settings }
        if event["type"]?.string == "hostPressureUpdated" { pressure = HostPressure(payload) }
        if event["type"]?.string == "settingsPatched" { settings = settings.patched(set: payload["set"], reset: payload["reset"]) }
      }
    }
  }

  private func followTerminals(_ connection: Connection) async throws {
    try await connection.stream("subscribeTerminalMetadata", [:]) { events in
      var running = runningTerminals
      func note(_ terminal: JSON, isRunning: Bool) {
        guard let thread = terminal["threadId"]?.string, let id = terminal["terminalId"]?.string else { return }
        if isRunning { running[thread, default: []].insert(id) } else { running[thread]?.remove(id) }
        if running[thread]?.isEmpty == true { running[thread] = nil }
      }
      for event in events {
        switch event["type"]?.string {
        case "snapshot":
          running = [:]
          for terminal in event["terminals"]?.array ?? [] { note(terminal, isRunning: terminal["hasRunningSubprocess"] == true) }
        case "upsert": if let terminal = event["terminal"] { note(terminal, isRunning: terminal["hasRunningSubprocess"] == true) }
        case "remove": note(event, isRunning: false)
        default: break
        }
      }
      if running != runningTerminals { runningTerminals = running }
    }
  }

  /// A tool server that an agent should have did not start.
  package var hasFailedTools: Bool {
    status == .online && providers.contains { $0["enabled"]?.bool != false && $0["mcpStartupFailures"]?.array?.isEmpty == false }
  }

  /// Asks for each project's image once per connection, and again when another file is chosen.
  private func loadImages(over connection: Connection) {
    let key = ObjectIdentifier(connection)
    if imagesAsked?.connection != key { imagesAsked = (key, [:]) }
    for project in shell.projects where !project.isArchived {
      let source = "\(project.path)\n\(project.imagePath ?? "")"
      if project.icon != nil || imagesAsked?.projects[project.id] == source { continue }
      imagesAsked?.projects[project.id] = source
      Task { @MainActor [weak self] in
        // An answer that didn't come says nothing about the image, so what is shown stays.
        do {
          let data = try await connection.image(of: project)
          self?.images[project.id] = data.flatMap { NSImage(data: $0) }
        } catch {}
      }
    }
  }

  // MARK: Reading

  package func project(_ id: String?) -> Project? { shell.projects.first { $0.id == id } }
  /// For tests: other agents than the machine has.
  package func pretend(_ providers: JSON) { (agents, self.providers) = (Agent.list(providers), providers.array ?? []) }
  package func agent(_ id: String?) -> Agent? { agents.first { $0.id == id } }

  package func startDefaults(projectId: String) -> StartDefaults { StartDefaults(settings: settings, project: project(projectId)) }

  /// A beta of T3, turned on for each machine.
  package var hasGroups: Bool { capabilities["threadGroups"]?.bool == true && settings["threadGroupsEnabled"]?.bool == true }

  /// The threads for the sidebar, without their groups where those are not shown.
  private func withoutHiddenTags(_ threads: [ThreadSummary]) -> [ThreadSummary] {
    guard settings["hideTaggedThreads"]?.bool == true else { return threads }
    let hidden = Set((settings["hiddenThreadTags"]?.array ?? []).compactMap { $0.string?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    return threads.filter { hidden.isDisjoint(with: $0.tags) }
  }

  package var listed: [ThreadSummary] {
    let shown = withoutHiddenTags(shell.listed)
    if hasGroups, !Choices.shared.groupsByProject { return shown }
    return shown.map {
      var thread = $0
      thread.group = nil
      return thread
    }
  }

  /// What a new thread may do. While the settings are unknown it asks first, never the other way.
  package func defaultMode(projectId: String) -> RuntimeMode { hasSettings ? startDefaults(projectId: projectId).mode : .askFirst }

  /// What a new thread starts with: the model from the settings, else what was used last there or anywhere.
  package func defaultModel(projectId: String) -> ModelChoice? {
    if let choice = startDefaults(projectId: projectId).model, agent(choice.agentId)?.isReady == true { return choice }
    let recent = shell.threads.values.sorted { $0.lastMessageAt > $1.lastMessageAt }.filter { agent($0.model?.agentId)?.isReady == true }
    if let choice = (recent.first { $0.projectId == projectId } ?? recent.first)?.model { return choice }
    guard let agent = agents.first(where: { $0.isReady && !$0.models.isEmpty }) else { return nil }
    return ModelChoice(agentId: agent.id, model: (agent.models.first(where: \.isDefault) ?? agent.models[0]).id)
  }

  // MARK: Changing

  /// Sends a change and returns the answer. A connection lost on the way leaves it unknown whether
  /// the server got the request, so the same one goes out again on the next connection.
  @discardableResult package func deliver(_ request: Command.Request) async throws -> JSON {
    var used: Connection?
    for attempt in 0..<3 {
      guard let connection = try await freshConnection(after: used) else { break }
      used = connection
      do {
        return try await connection.run(request)
      } catch ConnectionError.closed where attempt < 2 {
        continue
      }
    }
    throw used == nil ? NotConnected(name: name) : ConnectionError.unanswered
  }

  /// The current connection once it is online, waiting a little for a new one when it was lost.
  private func freshConnection(after used: Connection?) async throws -> Connection? {
    for _ in 0..<60 {
      if status == .online, let connection, connection !== used { return connection }
      try await Task.sleep(for: .milliseconds(250))
    }
    return nil
  }

  package struct NotConnected: LocalizedError {
    package let name: String
    package var errorDescription: String? { "Not connected to \(name) right now. Nothing was sent." }
  }
}
