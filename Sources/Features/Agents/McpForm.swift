import O2Core
import SwiftUI
import T3Kit

/// What the server form was opened for.
enum McpMode {
  case add(project: String?)
  case edit(name: String, config: JSON, project: String?)
  case imported(server: JSON)

  var title: String {
    switch self {
    case .add: "Add an MCP Server"
    case .edit(let name, _, _): "Edit \(name)"
    case .imported(let server): "Add \(server["name"]?.string ?? "Server") to T3 Code"
    }
  }

  var project: String? {
    switch self {
    case .add(let project), .edit(_, _, let project): project
    case .imported: nil
    }
  }

  func draft(_ settings: JSON) -> McpDraft {
    switch self {
    case .add: return McpDraft()
    case .edit(let name, let config, let project):
      var draft = McpDraft(name: name, transport: config["transport"])
      draft.eager = Mcp.startsEagerly(settings, project: project, name: name)
      draft.openedEager = draft.eager
      return draft
    case .imported(let server):
      let taken = Set(settings["mcpServers"]?.object?.keys.map { $0 } ?? [])
      return McpDraft(name: Mcp.suggestedName(server["name"]?.string ?? "", taken: taken), transport: server["transport"])
    }
  }
}

struct McpSheet: View {
  let server: Server
  let mode: McpMode
  @State private var draft = McpDraft()
  @State private var tried = false
  private var store: Store { .shared }

  private var siblings: [String: JSON] {
    let settings = store.settings(of: server)
    return mode.project.map { Mcp.projectConfigs(settings, project: $0) } ?? settings["mcpServers"]?.object ?? [:]
  }

  private var taken: Set<String> {
    var names = Set(siblings.keys)
    if case .edit(let name, _, _) = mode { names.remove(name) }
    return names
  }

  var body: some View {
    let problem = Mcp.problem(draft, taken: taken)
    let isEdit = if case .edit = mode { true } else { false }
    SheetForm(
      title: mode.title, action: isEdit ? "Save" : "Add",
      // An untouched form isn't told off before anything was tried.
      problem: tried || !draft.name.isEmpty ? problem?.text : nil, save: save
    ) {
      if case .imported(let found) = mode {
        Section {
          Text("Every agent gets it from T3 Code. The agent’s own config stays as it is.")
          let dropped = (found["dropped"]?.array ?? []).compactMap(\.string)
          if !dropped.isEmpty { Text("T3 Code doesn’t keep these settings: \(dropped.joined(separator: ", "))") }
        }
      }
      Section {
        TextField("Name", text: $draft.name, prompt: Text("tracker")).disabled(isEdit)
        Picker("How T3 Code reaches it", selection: $draft.isHTTP) {
          Text("Command").tag(false)
          Text("URL").tag(true)
        }
        .pickerStyle(.segmented)
        if draft.isHTTP {
          TextField("URL", text: $draft.url, prompt: Text("https://example.com/mcp"))
        } else {
          TextField("Command", text: $draft.command, prompt: Text("npx"))
        }
      }
      if !draft.isHTTP { arguments }
      variables
      if draft.isHTTP { client }
      Section {
        if !draft.isHTTP {
          Toggle(isOn: $draft.eager) {
            Titled(
              "Start with every session",
              "Agents otherwise start it when they first use one of its tools. Turn this on for a server that watches files or opens a port.")
          }
          .disabled(store.locked("eagerMcpServers", on: server) != nil)
        }
        Text(mode.project == nil ? "Every agent in this environment gets it." : "Only agents working in this project get it.")
          .foregroundStyle(.secondary)
      }
    }
    .onAppear {
      draft = mode.draft(store.settings(of: server))
      if let made = AgentsStudio.shared.draft {
        draft = made
        AgentsStudio.shared.draft = nil
      }
    }
    .onDisappear { draft = McpDraft() }
  }

  private var arguments: some View {
    Section("Arguments") {
      ForEach(draft.args.indices, id: \.self) { index in
        HStack {
          TextField("Argument \(index + 1)", text: argument(index), axis: .vertical).labelsHidden()
          Button("Remove Argument", systemImage: "minus.circle") { draft.args.remove(at: index) }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
      }
      Button("Add Argument", systemImage: "plus") { draft.args.append("") }
    }
  }

  private func argument(_ index: Int) -> Binding<String> {
    Binding(
      get: { draft.args.indices.contains(index) ? draft.args[index] : "" },
      set: { if draft.args.indices.contains(index) { draft.args[index] = $0 } })
  }

  private var variables: some View {
    Section(draft.isHTTP ? "Headers" : "Environment Variables") {
      ForEach($draft.variables) { $variable in
        HStack {
          TextField("Name", text: $variable.name, prompt: Text(draft.isHTTP ? "Authorization" : "API_KEY")).labelsHidden()
          if variable.sensitive {
            SecureField("Value", text: $variable.value, prompt: Text(variable.savedAs == nil ? "Value" : "Saved. Type to replace it."))
              .labelsHidden()
          } else {
            TextField("Value", text: $variable.value, prompt: Text("Value")).labelsHidden()
          }
          Toggle("Secret", isOn: $variable.sensitive).toggleStyle(.checkbox).disabled(variable.keepsSavedValue)
          Button("Remove", systemImage: "minus.circle") { draft.variables.removeAll { $0.id == variable.id } }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
      }
      Button(draft.isHTTP ? "Add Header" : "Add Variable", systemImage: "plus") { draft.variables.append(McpDraft.Variable()) }
      Text("Write ${NAME} to read a value from the environment’s variables instead of saving it here.")
        .font(.caption).foregroundStyle(.secondary)
    }
  }

  private var client: some View {
    Section("Sign-In") {
      Picker("Client registration", selection: $draft.manualClient) {
        Text("Automatic").tag(false)
        Text("Manual").tag(true)
      }
      if draft.manualClient {
        TextField("Client ID", text: $draft.clientID)
        SecureField(
          "Client secret", text: $draft.clientSecret,
          prompt: Text(draft.secretSaved ? "Saved. Type to replace it." : "Only if the client has one"))
        TextField("Issuer, if not the server’s own", text: $draft.issuer)
        TextField("Token endpoint, if not on the issuer’s address", text: $draft.tokenEndpoint)
      }
    }
  }

  private func save() async {
    tried = true
    guard Mcp.problem(draft, taken: taken) == nil else { return }
    let canSetStartup = store.locked("eagerMcpServers", on: server) == nil
    var previous: JSON?
    var enabled = true
    switch mode {
    case .edit(let name, _, _): previous = siblings[name]
    case .imported(let found): enabled = (found["sources"]?.array ?? []).contains { $0["disabled"]?.bool != true }
    case .add: break
    }
    if case .edit = mode, previous == nil {
      store.failure = "That server was removed on another device."
      store.sheet = nil
      return
    }
    let plan = Mcp.save(draft, previous: previous, projectID: mode.project, enabled: enabled, canSetStartup: canSetStartup)
    // A sign-out that fails saves nothing, so the old sign-in can't follow the new address.
    if let signOut = plan.signOut, await store.call(server, "mcpGateway.signOut", signOut) == nil { return }
    if await store.update(server, secret: true, { _ in .init(patch: plan.patch) }) {
      draft = McpDraft()
      store.sheet = nil
    }
  }
}
