import Foundation
import O2Core
import Observation
import T3Kit

/// What a settings pane has up in front of it.
enum Sheet: Identifiable {
  case addAgent
  case variable(provider: String, name: String?)
  case model(provider: String, slug: String?)
  case mcp(McpMode)
  case secret(SavedSecret)
  case secretProvider(id: String?)
  var id: String {
    switch self {
    case .addAgent: "add"
    case .variable(let provider, let name): "variable \(provider) \(name ?? "")"
    case .model(let provider, let slug): "model \(provider) \(slug ?? "")"
    case .mcp(let mode): "mcp \(mode.title)"
    case .secret(let secret): "secret \(secret.id)"
    case .secretProvider(let id): "secretProvider \(id ?? "")"
    }
  }
}

/// Something that can't be taken back, waiting for a yes.
struct Confirmation: Identifiable {
  let id = UUID()
  var title: String
  var message: String
  var action: String
  var run: () async -> Void
}

/// What the panes show and change. The machines hold the truth.
@Observable final class Store {
  static let shared = Store()

  /// The machine the panes are about.
  var scope: Server.ID?
  /// The provider whose page is open.
  var selected: String?
  /// The project the tools pane is about. Nil is every project.
  var project: String?
  var sheet: Sheet?
  var confirmation: Confirmation?
  var failure: String?
  private(set) var configs: [Server.ID: JSON] = [:]
  private(set) var saving = 0

  /// Sign-ins and installs, by machine and provider.
  var signIns: [String: SignIn] = [:]
  var installs: [String: Installation] = [:]
  /// Provider fields a studio step made up, laid over what the machine reports.
  var overrides: [String: JSON] = [:]

  /// A machine's answer to a change, shown until its own copy moves on from what it was.
  private var answers: [Server.ID: (over: JSON, settings: JSON)] = [:]
  /// One write at a time for each machine, so a change is built from the last one.
  @ObservationIgnored private var queues: [Server.ID: Task<Bool, Never>] = [:]

  func key(_ server: Server, _ provider: String) -> String { "\(server.id)/\(provider)" }

  /// The machine in view.
  func machine(_ model: AppModel) -> Server? { model.server(scope) ?? model.localServer ?? model.servers.first }

  func settings(of server: Server) -> JSON {
    if let answer = answers[server.id], answer.over == server.settings { return answer.settings }
    return server.settings
  }

  func providers(of server: Server) -> [Provider] {
    (configs[server.id]?["providers"]?.array ?? []).map { json in
      var json = json
      if let made = overrides[json["instanceId"]?.string ?? ""] { json = json.patched(set: made, reset: nil) }
      return Provider(json)
    }
  }

  func provider(_ id: String, of server: Server) -> Provider? { providers(of: server).first { $0.id == id } }

  func rows(of server: Server) -> [Row] {
    Instances.rows(settings: settings(of: server), reported: providers(of: server).map(\.id))
  }

  func row(_ id: String, of server: Server) -> Row? { rows(of: server).first { $0.id == id } }

  /// The organization that pins a setting, if one does.
  func locked(_ path: String, on server: Server) -> String? {
    guard let policy = configs[server.id]?["managedPolicy"] else { return nil }
    let locked = (policy["lockedSettings"]?.array ?? []).compactMap(\.string)
    guard locked.contains(where: { path == $0 || path.hasPrefix($0 + ".") }) else { return nil }
    return policy["organization"]?.string ?? "your organization"
  }

  func supports(_ capability: String, _ server: Server) -> Bool {
    configs[server.id]?["environment"]?["capabilities"]?[capability]?.bool == true
  }

  // MARK: Following

  func follow(_ server: Server) async {
    await listen(server, "subscribeServerConfig", [:]) { [weak self] event in
      guard let self else { return }
      if let config = event["config"] {
        configs[server.id] = config
      } else if let payload = event["payload"] {
        var config = configs[server.id] ?? [:]
        for key in ["providers", "settings", "managedPolicy"] { if let value = payload[key] { config = config.with(key, value) } }
        configs[server.id] = config
      }
    }
  }

  /// A provider's sign-in and install, for as long as its page is open.
  func followSignIn(_ server: Server, _ provider: String) async {
    let key = key(server, provider)
    await listen(server, "provider.auth.subscribe", ["instanceId": .string(provider)]) { [weak self] in self?.signIns[key] = SignIn($0) }
  }

  func followInstall(_ server: Server, _ provider: String) async {
    let key = key(server, provider)
    await listen(server, "provider.install.subscribe", ["instanceId": .string(provider)]) { [weak self] in
      self?.installs[key] = Installation($0)
    }
  }

  private func listen(_ server: Server, _ method: String, _ payload: JSON, _ take: (JSON) -> Void) async {
    guard let connection = server.connection else { return }
    // Without it the page shows what the provider list says, which is enough to go on.
    try? await connection.stream(method, payload) { events in
      for event in events { take(event) }
    }
  }

  // MARK: Changing

  struct Change {
    var patch: JSON = [:]
    var mutation: JSON?
  }

  /// Makes a change built from the machine's latest settings. `secret` keeps a server's words off the screen.
  @discardableResult
  func update(_ server: Server, secret: Bool = false, _ change: @escaping (JSON) -> Change?) async -> Bool {
    let before = queues[server.id]
    let write = Task { () -> Bool in
      _ = await before?.value
      return await send(server, secret: secret, change)
    }
    queues[server.id] = write
    return await write.value
  }

  private func send(_ server: Server, secret: Bool, _ change: (JSON) -> Change?) async -> Bool {
    let current = settings(of: server)
    guard let made = change(current) else {
      failure = "That was changed on another device. Look again, then retry."
      return false
    }
    var payload: JSON = ["patch": made.patch]
    payload = payload.with("providerInstanceMutation", made.mutation)
    saving += 1
    defer { saving -= 1 }
    guard let settings = await call(server, "server.updateSettings", payload, secret: secret) else { return false }
    if settings.object != nil { answers[server.id] = (server.settings, settings) }
    return true
  }

  /// The answer, or nil with the reason on screen.
  @discardableResult
  func call(
    _ server: Server, _ method: String, _ payload: JSON, limit: Duration = .seconds(60), secret: Bool = false
  ) async -> JSON? {
    failure = nil
    guard let connection = server.connection else {
      failure = "Connect \(server.name) to change this."
      return nil
    }
    do {
      return try await connection.call(method, payload, limit: limit)
    } catch {
      // A refusal can quote what it was sent.
      failure = secret
        ? "Could not save on \(server.name). Try again." : error.localizedDescription.components(separatedBy: .newlines)[0]
      return nil
    }
  }

  // MARK: Providers

  /// Changes one provider's settings.
  func change(_ server: Server, _ id: String, _ edit: @escaping (JSON) -> JSON?) async -> Bool {
    let providers = providers(of: server)
    return await update(server) { settings in
      guard let row = Instances.rows(settings: settings, reported: providers.map(\.id)).first(where: { $0.id == id }),
        let next = edit(row.instance)
      else { return nil }
      let chosen = settings["textGenerationModelSelection"]?["instanceId"]?.string ?? "codex"
      let plan = Instances.update(
        id, previous: row.instance, next: next,
        textGenerationProvider: Instances.textGenerationProvider(chosen: chosen, providers: providers))
      return Change(patch: plan.patch, mutation: plan.mutation)
    }
  }

  func refresh(_ server: Server, provider: String? = nil) async {
    var payload: JSON = ["refreshModels": true]
    if let provider { payload = payload.with("instanceId", .string(provider)) }
    await call(server, "server.refreshProviders", payload, limit: .seconds(120))
  }
}
