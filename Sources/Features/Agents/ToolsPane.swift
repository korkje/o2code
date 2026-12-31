import O2Core
import SwiftUI
import T3Kit

/// What the tools pane asked its machine, kept by machine and project.
@Observable final class ToolsStore {
  static let shared = ToolsStore()

  var gateways: [String: JSON] = [:]
  var lists: [String: JSON] = [:]
  var found: [Server.ID: JSON] = [:]
  var failed: Set<String> = []
  /// The agent the found servers and skills are narrowed to.
  var agent = "all"
  /// The server being signed in to, and the page to approve it on.
  var signingIn: (name: String, project: String?, url: URL?)?

  func key(_ server: Server, _ project: String?) -> String { "\(server.id)/\(project ?? "")" }

  func load(_ server: Server, project: String?) async {
    guard let connection = server.connection else { return }
    let key = key(server, project)
    let scope: JSON = project.map { ["projectId": .string($0)] } ?? [:]
    failed.remove(key)
    do {
      var gateway = try await connection.call("mcpGateway.servers", scope, limit: .seconds(60))
      // An older server answers with the environment's servers whatever was asked.
      if project != nil, gateway["projectId"]?.string != project { gateway = gateway.with("servers", []) }
      gateways[key] = gateway
    } catch {
      if !Task.isCancelled { failed.insert(key) }
    }
    if let list = try? await connection.call("tools.list", scope, limit: .seconds(60)) { lists[key] = list }
    if let servers = try? await connection.call("tools.agentMcpServers", [:], limit: .seconds(60)) { found[server.id] = servers }
  }
}

struct ToolsPane: View {
  var body: some View {
    Frame { server in ToolsPage(server: server) }
  }
}

private struct ToolsPage: View {
  let server: Server
  private var store: Store { .shared }
  private var tools: ToolsStore { .shared }

  var body: some View {
    let settings = store.settings(of: server)
    let projects = server.shell.projects.filter { !$0.isArchived }
    let project = projects.contains { $0.id == store.project } ? store.project : nil
    let gateway = tools.gateways[tools.key(server, project)]
    Group {
      ScrollViewReader { scroll in
        Form {
          if !projects.isEmpty {
            Picker("Project", selection: Binding(get: { project }, set: { store.project = $0 })) {
              Text("All Projects").tag(String?.none)
              ForEach(projects, id: \.id) { Text($0.title).tag(Optional($0.id)) }
            }
          }
          Failures(server: server, settings: settings, project: project)
          if let project { ProjectServers(server: server, settings: settings, project: project, gateway: gateway) }
          ServerList(server: server, settings: settings, project: project, gateway: gateway).id("servers")
          SkillList(server: server, settings: settings, project: project).id("skills")
          Approvals(server: server, settings: settings)
          if project == nil { FoundList(server: server, settings: settings).id("found") }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
        .task(id: AgentsStudio.shared.scroll) {
          guard let target = AgentsStudio.shared.scroll else { return }
          try? await Task.sleep(for: .milliseconds(100))
          scroll.scrollTo(target, anchor: .top)
          AgentsStudio.shared.scroll = nil
        }
      }
    }
    .task(id: Reload(server: tools.key(server, project), servers: settings["mcpServers"], overrides: settings["projectSettingsOverrides"],
      off: settings["disabledSkills"], online: server.status == .online)) { await tools.load(server, project: project) }
    .onDisappear { tools.signingIn = nil }
  }

  private struct Reload: Hashable {
    let server: String
    let servers: JSON?
    let overrides: JSON?
    let off: JSON?
    let online: Bool
  }
}

/// Servers an agent could not start.
private struct Failures: View {
  let server: Server
  let settings: JSON
  let project: String?
  private var store: Store { .shared }

  private struct Failure: Identifiable {
    var name: String
    var agent: String
    var definedBy: String
    var project: String?
    var canDisable: Bool
    var signIn: JSON?
    var id: String { "\(agent) \(name) \(project ?? "")" }
  }

  var body: some View {
    let failures = store.providers(of: server).filter(\.enabled).flatMap { provider in
      provider.mcpFailures.compactMap { json -> Failure? in
        guard let name = json["name"]?.string, !Mcp.isAgentServerOff(settings, name) else { return nil }
        let own = json["projectId"]?.string
        guard project == nil || own == nil || own == project else { return nil }
        return Failure(
          name: name, agent: provider.displayName ?? Driver.named(provider.driver)?.label ?? provider.driver,
          definedBy: json["definedBy"]?.string ?? "", project: own, canDisable: json["canDisable"]?.bool == true, signIn: json["signIn"])
      }
    }
    if !failures.isEmpty {
      Section("Needs Attention") {
        ForEach(failures) { failure in
          LabeledContent {
            HStack {
              if let signIn = failure.signIn {
                Button("Sign In…") { start(failure, signIn) }
              }
              action(failure)
            }
            .disabled(server.status != .online)
          } label: {
            Text(failure.signIn == nil ? "\(failure.name) failed to start in \(failure.agent)" : "\(failure.name) needs a sign-in in \(failure.agent)")
          }
        }
      }
    }
  }

  @ViewBuilder private func action(_ failure: Failure) -> some View {
    switch failure.definedBy {
    case "agent" where failure.canDisable && !Mcp.isT3Server(settings, failure.name):
      Button("Turn Off") {
        Task { await store.update(server) { _ in .init(patch: ["setAgentMcpServerOff": ["name": .string(failure.name), "off": true]]) } }
      }
    case "settings":
      if let config = settings["mcpServers"]?[failure.name] {
        Button("Edit…") { store.sheet = .mcp(.edit(name: failure.name, config: config, project: nil)) }
      }
    case "project":
      if let own = failure.project, let config = Mcp.projectConfigs(settings, project: own)[failure.name] {
        Button("Edit…") { store.sheet = .mcp(.edit(name: failure.name, config: config, project: own)) }
      }
    default: EmptyView()
    }
  }

  /// A sign-in an agent asked for while starting, which belongs to its thread.
  private func start(_ failure: Failure, _ signIn: JSON) {
    let payload: JSON = [
      "threadId": signIn["threadId"] ?? "", "providerThreadId": signIn["providerThreadId"] ?? "", "server": .string(failure.name),
    ]
    Task {
      guard let answer = await store.call(server, "provider.mcpSignIn.start", payload) else { return }
      ToolsStore.shared.signingIn = (failure.name, nil, WebAddress.url(answer["authorizationUrl"]?.string))
    }
  }
}

private struct ProjectServers: View {
  let server: Server
  let settings: JSON
  let project: String
  let gateway: JSON?

  var body: some View {
    let configs = Mcp.projectConfigs(settings, project: project)
    Section {
      ForEach(configs.keys.sorted(), id: \.self) { name in
        ServerRow(
          server: server, name: name, config: configs[name], project: project, isOwn: true,
          state: (gateway?["servers"]?.array ?? []).first { $0["name"]?.string == name }, settings: settings)
      }
      Button("Add Server to This Project…", systemImage: "plus") { Store.shared.sheet = .mcp(.add(project: project)) }
        .disabled(server.status != .online || !Store.shared.supports("projectMcpServerEdits", server))
    } header: {
      Text("This Project’s Servers")
    } footer: {
      Text("Only agents working in this project get these.").foregroundStyle(.secondary)
    }
  }
}

private struct ServerList: View {
  let server: Server
  let settings: JSON
  let project: String?
  let gateway: JSON?
  private var tools: ToolsStore { .shared }

  var body: some View {
    let configs = settings["mcpServers"]?.object ?? [:]
    let states = gateway?["servers"]?.array ?? []
    let projectOwn = project.map { Mcp.projectConfigs(settings, project: $0) } ?? [:]
    // In a project the gateway lists only the project's own servers, so the environment's are read without states.
    let names = configs.keys.sorted { a, b in
      let left = rank(a, states)
      let right = rank(b, states)
      return left == right ? a.localizedStandardCompare(b) == .orderedAscending : left < right
    }
    Section {
      if tools.failed.contains(tools.key(server, project)) {
        LabeledContent("Couldn’t check your MCP servers") {
          Button("Try Again") { Task { await tools.load(server, project: project) } }
        }
      } else if gateway == nil {
        HStack {
          ProgressView().controlSize(.small)
          Text("Checking your MCP servers…")
        }
      }
      if let off = Mcp.gatewayOffText(enabled: gateway?["enabled"]?.bool ?? true, servers: states) {
        Label(off, systemImage: "exclamationmark.triangle")
      }
      if names.isEmpty {
        LabeledContent { EmptyView() } label: { Titled("No MCP servers", "Add one here, or from the servers your agents use below.") }
      }
      ForEach(names, id: \.self) { name in
        ServerRow(
          server: server, name: name, config: configs[name], project: project, isOwn: false,
          state: states.first { $0["name"]?.string == name }, settings: settings,
          isReplaced: projectOwn[name] != nil)
      }
      // A project's own are added in its section above.
      if project == nil {
        Button("Add Server…", systemImage: "plus") { Store.shared.sheet = .mcp(.add(project: nil)) }
          .disabled(server.status != .online)
      }
    } header: {
      Text("MCP Servers")
    } footer: {
      Text(project == nil ? "Every agent in this environment gets them." : "Turn one off to keep it out of this project.")
        .foregroundStyle(.secondary)
    }
  }

  private func rank(_ name: String, _ states: [JSON]) -> Int {
    guard let state = states.first(where: { $0["name"]?.string == name }) else { return 3 }
    return Mcp.Group.allCases.firstIndex(of: Mcp.group(state)) ?? 3
  }
}

private struct ServerRow: View {
  let server: Server
  let name: String
  let config: JSON?
  let project: String?
  /// The project's own, not the environment's.
  let isOwn: Bool
  let state: JSON?
  let settings: JSON
  var isReplaced = false
  @State private var callback = ""
  private var store: Store { .shared }
  private var tools: ToolsStore { .shared }

  private var transport: JSON? { config?["transport"] }
  private var summary: String {
    transport?["url"]?.string
      ?? ([transport?["command"]?.string ?? ""] + (transport?["args"]?.array ?? []).compactMap(\.string)).joined(separator: " ")
  }

  var body: some View {
    let note = Mcp.note(state, config: config, inProject: isOwn)
    let signedIn = state?["signIn"]?.string == "signed-in"
    let needsSignIn = state.map { Mcp.group($0) == .needsSignIn } ?? false
    let editable = isOwn || project == nil
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        icon
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(name)
            if signedIn, note == nil { Text("Signed in").font(.caption).foregroundStyle(.secondary) }
            if needsSignIn { Text("Needs sign-in").font(.caption).fixedSize() }
            if let note { Text(note.label).font(.caption).foregroundStyle(.secondary).help(note.detail) }
          }
          Text(isReplaced ? "Replaced by this project’s server of the same name." : summary)
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(summary)
        }
        Spacer(minLength: 8)
        if state.map(Mcp.offersSignIn) == true, editable { Button("Sign In…") { signIn() } }
        Menu {
          if signedIn { Button("Sign Out") { signOut() } }
          if state != nil { Button("Check Again") { Task { await tools.load(server, project: project) } } }
          if editable, let config {
            Button("Edit…") { store.sheet = .mcp(.edit(name: name, config: config, project: isOwn ? project : nil)) }
            Button("Remove…", role: .destructive) { remove() }
          }
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(name)")
        Toggle("Use \(name)", isOn: Binding(get: { isOn }, set: { turn($0) }))
          .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(isReplaced)
      }
      if let note, note.label == "Untrusted certificate" { Text(note.detail).font(.caption).foregroundStyle(.secondary) }
      if let flow = tools.signingIn, flow.name == name, flow.project == (isOwn ? project : nil) { signInSteps(flow.url) }
    }
    .disabled(server.status != .online)
  }

  @ViewBuilder private var icon: some View {
    if let image = state?["icon"]?.string.flatMap(Self.image) {
      Image(nsImage: image).resizable().scaledToFit().frame(width: 20, height: 20).accessibilityHidden(true)
    } else {
      Image(systemName: transport?["type"]?.string == "http" ? "network" : "terminal").frame(width: 20).foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }
  }

  private static func image(_ dataURL: String) -> NSImage? {
    guard dataURL.hasPrefix("data:"), let comma = dataURL.firstIndex(of: ","), dataURL[..<comma].hasSuffix("base64"),
      let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]))
    else { return nil }
    return NSImage(data: data)
  }

  private var isOn: Bool {
    if let project, !isOwn {
      return settings["projectSettingsOverrides"]?[project]?["mcpServers"]?[name]?["enabled"]?.bool ?? config?["enabled"]?.bool ?? true
    }
    return config?["enabled"]?.bool ?? true
  }

  private func turn(_ on: Bool) {
    let project = project
    let name = name
    let isOwn = isOwn
    Task {
      await store.update(server) { settings in
        if let project { return .init(patch: Mcp.projectSwitch(settings, project: project, name: name, on: on)) }
        guard let config = settings["mcpServers"]?[name], !isOwn else { return nil }
        return .init(patch: ["mcpServers": [name: config.with("enabled", .bool(on))]])
      }
    }
  }

  private var scoped: JSON {
    let payload: JSON = ["server": .string(name)]
    return isOwn ? payload.with("projectId", project.map(JSON.string)) : payload
  }

  private func signIn() {
    Task {
      guard let answer = await store.call(server, "mcpGateway.signIn.start", scoped) else { return }
      tools.signingIn = (name, isOwn ? project : nil, WebAddress.url(answer["authorizationUrl"]?.string))
    }
  }

  @ViewBuilder private func signInSteps(_ url: URL?) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if let url {
        HStack {
          Link(destination: url) { Label("Open Sign-In Page", systemImage: "arrow.up.forward.square") }
          Button("Copy Sign-In Link") { copyText(url.absoluteString) }
          Button("Cancel") { tools.signingIn = nil }
        }
        HStack {
          SecureField("Address after approving", text: $callback, prompt: Text("If the final localhost page does not load, paste its full URL here."))
            .labelsHidden().onSubmit(complete)
          Button("Continue", action: complete).disabled(callback.isEmpty)
        }
      } else {
        Text("This sign-in link is not a web address, so it was not opened.")
      }
    }
  }

  private func complete() {
    let address = callback.trimmingCharacters(in: .whitespacesAndNewlines)
    callback = ""
    guard !address.isEmpty else { return }
    let payload = scoped.with("callbackUrl", .string(address))
    Task {
      if await store.call(server, "mcpGateway.signIn.complete", payload, secret: true) != nil {
        tools.signingIn = nil
        await tools.load(server, project: project)
      }
    }
  }

  private func signOut() {
    Task {
      if await store.call(server, "mcpGateway.signOut", scoped) != nil { await tools.load(server, project: project) }
    }
  }

  private func remove() {
    let removal = Mcp.removal(name, transport: transport, project: isOwn ? project : nil)
    store.confirmation = Confirmation(title: "Remove \(name)?", message: Mcp.removalNote(transport: transport), action: "Remove") {
      // A sign-out that fails keeps the server, so no sign-in is left behind.
      if let signOut = removal.signOut, await store.call(server, "mcpGateway.signOut", signOut) == nil { return }
      await store.update(server) { _ in .init(patch: removal.patch) }
    }
  }
}

private struct SkillList: View {
  let server: Server
  let settings: JSON
  let project: String?
  private var store: Store { .shared }
  private var tools: ToolsStore { .shared }

  var body: some View {
    @Bindable var tools = ToolsStore.shared
    let skills = tools.lists[tools.key(server, project)]?["skills"]?.array ?? []
    let agents = Array(Set(skills.flatMap { ($0["providers"]?.array ?? []).compactMap(\.string) })).sorted()
    let shown = skills.filter { tools.agent == "all" || !agents.contains(tools.agent) || ($0["providers"]?.array ?? []).contains(.string(tools.agent)) }
    Section {
      if agents.count > 1 {
        Picker("Agent", selection: $tools.agent) {
          Text("All agents").tag("all")
          ForEach(agents, id: \.self) { Text(name($0)).tag($0) }
        }
      }
      if skills.isEmpty {
        LabeledContent { EmptyView() } label: { Titled("No skills", "Skills your agents find show up here.") }
      }
      ForEach(shown, id: \.self) { skill in
        let title = skill["name"]?.string ?? ""
        Toggle(isOn: Binding(
          get: { !Skills.isOff(settings, project: project, name: title) },
          set: { on in Task { await store.update(server) { .init(patch: Skills.patch($0, project: project, name: title, on: on)) } } })
        ) {
          Text(title)
          Text(
            [(skill["providers"]?.array ?? []).compactMap(\.string).map(name).joined(separator: ", "), skill["description"]?.string]
              .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
          )
          .lineLimit(2)
        }
        .toggleStyle(.switch).disabled(server.status != .online)
      }
    } header: {
      Text("Skills")
    }
  }

  private func name(_ provider: String) -> String { store.row(provider, of: server)?.name ?? provider }
}

/// T3 tools Codex was told to use without asking.
private struct Approvals: View {
  let server: Server
  let settings: JSON
  private var store: Store { .shared }

  var body: some View {
    let approvals = settings["codexMcpToolApprovals"]?.array ?? []
    if !approvals.isEmpty {
      Section("T3 Tool Approvals") {
        ForEach(approvals, id: \.self) { approval in
          LabeledContent {
            Button("Revoke") { revoke([approval]) }
          } label: {
            Titled(approval["tool"]?.string ?? "", detail(approval))
          }
        }
        Button("Reset All", role: .destructive) { revoke(approvals) }
      }
      .disabled(server.status != .online)
    }
  }

  private func detail(_ approval: JSON) -> String {
    let project = server.shell.projects.first { $0.id == approval["projectId"]?.string }?.title
    let agent = approval["instanceId"]?.string.flatMap { store.row($0, of: server)?.name }
    return [agent, project].compactMap(\.self).joined(separator: " · ")
  }

  private func revoke(_ approvals: [JSON]) {
    Task { await store.update(server) { _ in .init(patch: ["revokeCodexMcpToolApprovals": .array(approvals)]) } }
  }
}

/// Servers set up in the agents' own settings, to add to T3 Code.
private struct FoundList: View {
  let server: Server
  let settings: JSON
  private var store: Store { .shared }
  private var tools: ToolsStore { .shared }
  @State private var agent = "all"

  var body: some View {
    let servers = tools.found[server.id]?["servers"]?.array ?? []
    let configs = settings["mcpServers"]?.object ?? [:]
    let drivers = Array(Set(servers.flatMap { ($0["sources"]?.array ?? []).compactMap { $0["driver"]?.string } })).sorted()
    let shown = drivers.contains(agent) ? agent : "all"
    let list = servers
      .filter { shown == "all" || ($0["sources"]?.array ?? []).contains { $0["driver"]?.string == shown } }
      .sorted { a, b in (rank(a, configs), a["name"]?.string ?? "") < (rank(b, configs), b["name"]?.string ?? "") }
    let found = Set(servers.compactMap { $0["name"]?.string })
    let unlisted = shown == "all"
      ? (settings["disabledAgentMcpServers"]?.array ?? []).compactMap(\.string).filter { Mcp.isAgentServerOff(settings, $0) && !found.contains($0) }
      : []
    Section("Found in Your Agents") {
      if drivers.count > 1 {
        Picker("Agent", selection: $agent) {
          Text("All agents").tag("all")
          ForEach(drivers, id: \.self) { Text(Driver.named($0)?.label ?? $0).tag($0) }
        }
      }
      if list.isEmpty, unlisted.isEmpty { Text("No MCP servers found").foregroundStyle(.secondary) }
      ForEach(list, id: \.self) { entry in row(entry, configs) }
      ForEach(unlisted, id: \.self) { name in
        LabeledContent {
          Button("Turn Back On") { turnBackOn(name) }
        } label: {
          Titled(name, "Turned off in T3 Code.")
        }
      }
    }
  }

  private func rank(_ entry: JSON, _ configs: [String: JSON]) -> Int {
    if entry["transport"] == nil { return 2 }
    return Mcp.isInT3(name: entry["name"]?.string ?? "", transport: entry["transport"], configs: configs) ? 1 : 0
  }

  private func row(_ entry: JSON, _ configs: [String: JSON]) -> some View {
    let name = entry["name"]?.string ?? ""
    let sources = entry["sources"]?.array ?? []
    let where_ = sources.map { source in
      [source["agent"]?.string, source["project"]?.string.map { ($0 as NSString).lastPathComponent }]
        .compactMap(\.self).joined(separator: " · ")
    }
    let files = sources.map { "\($0["agent"]?.string ?? "") (\($0["file"]?.string ?? ""))" }.joined(separator: "\n")
    let off = Mcp.isAgentServerOff(settings, name)
    let state =
      off
      ? "Turned off in T3 Code."
      : entry["transport"] == nil
        ? "Uses SSE, which T3 Code doesn’t support."
        : Mcp.isInT3(name: name, transport: entry["transport"], configs: configs) ? "Already in T3 Code." : nil
    return LabeledContent {
      if off {
        Button("Turn Back On") { turnBackOn(name) }
      } else if state == nil {
        Button("Add…") { store.sheet = .mcp(.imported(server: entry)) }.disabled(server.status != .online)
      }
    } label: {
      Text(name)
      Text([Array(Set(where_)).sorted().joined(separator: ", "), state].compactMap(\.self).joined(separator: " · ")).help(files)
    }
  }

  private func turnBackOn(_ name: String) {
    Task { await store.update(server) { _ in .init(patch: ["setAgentMcpServerOff": ["name": .string(name), "off": false]]) } }
  }
}
