import AppKit
import Observation
import T3Kit

/// A thread or project on one of the connected servers.
package struct Ref: Hashable {
  package var server: Server.ID
  package var id: String
  package init(server: Server.ID, id: String) {
    self.server = server
    self.id = id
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
  package private(set) var name: String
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
  package private(set) var editors: [String] = []
  /// The settings the server keeps, by T3's names. Values it leaves out are the defaults.
  package private(set) var settings: JSON = [:]
  /// Until they arrive, nothing is known about what the person chose.
  package private(set) var hasSettings = false
  /// What this version of T3 can do. Null until it is known.
  package private(set) var capabilities = JSON.null
  /// The version of T3 Code it runs, once it has said so.
  package private(set) var version: String?
  /// The shortcuts set in T3 Code. Empty until they arrive.
  package private(set) var keyRules = KeyRules()
  package private(set) var connection: Connection?
  /// Images found in projects without a chosen icon, by project.
  package private(set) var images: [String: NSImage] = [:]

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
    name = saved.name
    shell = Shell(serverId: id)
  }

  package var saved: SavedServer { SavedServer(session: session, name: name, isThisMac: isThisMac) }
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
        do {
          // The shell of a lost connection stays on screen; its successor starts from a new snapshot.
          var shell = Shell(serverId: self.id)
          try await connection.stream(Shell.method, Shell.request) { items in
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
        connection.close()
        if Task.isCancelled { return }
        try? await Task.sleep(for: .seconds(delay))
        delay = min(delay * 2, 10)
      }
    }
  }

  package func close() {
    loop?.cancel()
    connection?.close()
    connection = nil
    status = .offline("Disconnected")
  }

  private func followConfig(_ connection: Connection) async throws {
    try await connection.stream("subscribeServerConfig", [:]) { events in
      for event in events {
        if let config = event["config"] {
          agents = Agent.list(config["providers"])
          providers = config["providers"]?.array ?? []
          editors = (config["availableEditors"]?.array ?? []).compactMap(\.string)
          name = config["environment"]?["label"]?.string ?? name
          environmentId = config["environment"]?["environmentId"]?.string
          kind = config["environment"]?["machine"]?.string
          version = config["environment"]?["serverVersion"]?.string
          capabilities = config["environment"]?["capabilities"] ?? [:]
          settings = config["settings"] ?? [:]
          hasSettings = config["settings"] != nil
          keyRules = KeyRules(config["keybindings"])
          onIdentity(self)
          continue
        }
        guard let payload = event["payload"] else { continue }
        if let providers = payload["providers"] { (agents, self.providers) = (Agent.list(providers), providers.array ?? []) }
        if let rules = payload["keybindings"] { keyRules = KeyRules(rules) }
        if let settings = payload["settings"] { self.settings = settings }
        if event["type"]?.string == "settingsPatched" { settings = settings.patched(set: payload["set"], reset: payload["reset"]) }
      }
    }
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
  package func agent(_ id: String?) -> Agent? { agents.first { $0.id == id } }

  package func startDefaults(projectId: String) -> StartDefaults { StartDefaults(settings: settings, project: project(projectId)) }

  /// A beta of T3, turned on for each machine.
  package var hasGroups: Bool { capabilities["threadGroups"]?.bool == true && settings["threadGroupsEnabled"]?.bool == true }

  /// The threads for the sidebar, without their groups where those are not shown.
  package var listed: [ThreadSummary] {
    if hasGroups, !Choices.shared.groupsByProject { return shell.listed }
    return shell.listed.map {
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
