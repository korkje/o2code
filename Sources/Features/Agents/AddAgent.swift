import O2Core
import SwiftUI
import T3Kit

/// What Add Agent holds while it is up.
@Observable final class AddDraft {
  enum Choice: Hashable {
    case driver(String)
    case chatGPT, registry, manual
    var driver: String {
      switch self {
      case .driver(let id): id
      case .chatGPT: "codex"
      case .registry, .manual: "acpRegistry"
      }
    }
  }
  static var current = AddDraft()

  var choice: Choice?
  var label = ""
  var idOverride: String?
  var isLocal = false
  var agentID = ""
  var command = ""
  var arguments = ""
  var query = ""
  var agent: JSON?
  var results: [JSON]?
  var searching = false

  func choose(_ choice: Choice, taken: Set<String>) {
    self.choice = choice
    idOverride = nil
    switch choice {
    case .driver(let id): label = Instances.defaultName(driver: id, taken: taken)
    case .chatGPT: label = "Personal"
    case .registry, .manual: label = ""
    }
  }

  func id(taken: Set<String>) -> String {
    idOverride ?? Instances.newID(driver: choice?.driver ?? "", label: label, taken: taken)
  }

  /// The settings entry this adds, or nil while something is missing.
  func instance() -> JSON? {
    guard let choice else { return nil }
    var config: JSON?
    switch choice {
    case .registry:
      guard let id = agent?["id"]?.string else { return nil }
      config = ["agentId": .string(id), "distribution": "auto"]
    case .manual:
      if isLocal {
        guard !command.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        config = ["source": "local", "commandPath": .string(command.trimmingCharacters(in: .whitespaces))]
        let args = arguments.split(separator: "\n").map(String.init)
        if !args.isEmpty { config = config?.with("commandArgs", .array(args.map(JSON.string))) }
      } else {
        guard !agentID.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        config = ["agentId": .string(agentID.trimmingCharacters(in: .whitespaces))]
      }
    default: break
    }
    return Instances.newInstance(driver: choice.driver, label: label, config: config, chatGPT: choice == .chatGPT)
  }
}

struct AddAgentSheet: View {
  let server: Server
  @State private var draft = AddDraft.current
  private var store: Store { .shared }

  var body: some View {
    let taken = Instances.takenIDs(store.settings(of: server))
    let id = draft.id(taken: taken)
    let problem = draft.choice == nil ? nil : Instances.idProblem(id, taken: taken)
    let managed = store.locked("providerInstances", on: server)
    SheetForm(
      title: "Add Agent", action: "Add", canSave: draft.instance() != nil && problem == nil && managed == nil,
      problem: managed.map { "Managed by \($0)." } ?? problem, height: draft.choice == .registry ? 420 : 320, save: save
    ) {
      Section {
        Picker("Agent", selection: Binding(get: { draft.choice }, set: { if let new = $0 { draft.choose(new, taken: taken) } })) {
          if draft.choice == nil { Text("Choose…").tag(AddDraft.Choice?.none) }
          ForEach(Driver.all.filter { $0.featured && $0.id != "acpRegistry" }) { driver in
            Text(driver.label).tag(Optional(AddDraft.Choice.driver(driver.id)))
            if driver.id == "codex" { Text("ChatGPT — Codex with your ChatGPT subscription").tag(Optional(AddDraft.Choice.chatGPT)) }
          }
          Divider()
          ForEach(Driver.all.filter { !$0.featured }) { driver in Text(driver.label).tag(Optional(AddDraft.Choice.driver(driver.id))) }
          Divider()
          Text("ACP Registry — search agents").tag(Optional(AddDraft.Choice.registry))
          Text("ACP agent, entered by hand").tag(Optional(AddDraft.Choice.manual))
        }
      }
      if draft.choice == .registry { registry }
      if draft.choice == .manual { manual }
      if draft.choice != nil {
        Section {
          TextField("Name", text: $draft.label)
          if draft.choice != .chatGPT {
            TextField("ID", text: Binding(get: { id }, set: { draft.idOverride = $0 })).monospaced()
          }
        }
      }
    }
  }

  @ViewBuilder private var registry: some View {
    Section {
      HStack {
        TextField("Search", text: $draft.query, prompt: Text("Agent name")).onSubmit(search)
        Button("Search", action: search).disabled(draft.searching)
      }
      if draft.searching {
        HStack {
          ProgressView().controlSize(.small)
          Text("Searching…")
        }
      }
      if let results = draft.results {
        if results.isEmpty { Text("No agents match.").foregroundStyle(.secondary) }
        ForEach(results, id: \.self) { agent in
          let chosen = draft.agent?["id"] == agent["id"]
          Button {
            draft.agent = agent
            draft.label = agent["name"]?.string ?? ""
            draft.idOverride = nil
          } label: {
            HStack {
              VStack(alignment: .leading, spacing: 1) {
                Text("\(agent["name"]?.string ?? "") \(Status.versionLabel(agent["version"]?.string) ?? "")")
                Text(agent["description"]?.string ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
              }
              Spacer()
              if chosen { Image(systemName: "checkmark") }
            }
            .contentShape(.rect)
          }
          .buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
        }
      }
    }
  }

  @ViewBuilder private var manual: some View {
    Section {
      Picker("Agent source", selection: $draft.isLocal) {
        Text("ACP Registry").tag(false)
        Text("Local command").tag(true)
      }
      if draft.isLocal {
        TextField("Command", text: $draft.command, prompt: Text("e.g. dsh"))
        TextField("Arguments, one per line", text: $draft.arguments, axis: .vertical).lineLimit(2...5)
      } else {
        TextField("Agent ID", text: $draft.agentID, prompt: Text("devin"))
      }
    }
  }

  private func search() {
    let query = String(draft.query.trimmingCharacters(in: .whitespaces).prefix(120))
    var payload: JSON = ["query": .string(query)]
    if query.isEmpty { payload = payload.with("limit", 100) }
    draft.searching = true
    Task {
      let found = await store.call(server, "server.searchAcpRegistry", payload)
      draft.results = found?["agents"]?.array ?? []
      draft.searching = false
    }
  }

  private func save() async {
    let taken = Instances.takenIDs(store.settings(of: server))
    let id = draft.id(taken: taken)
    guard let instance = draft.instance() else { return }
    let done = await store.update(server) { settings in
      guard settings["providerInstances"]?[id] == nil else { return nil }
      return .init(mutation: ["operation": "create", "instanceId": .string(id), "instance": instance])
    }
    guard done else { return }
    store.sheet = nil
    store.selected = id
    // An agent run from the registry is downloaded by its machine before first use.
    let config = instance["config"]
    if instance["driver"]?.string == "acpRegistry", config?["source"]?.string != "local", let agent = config?["agentId"] {
      await store.call(server, "server.prepareAcpRegistryAgent", ["agentId": agent], limit: .seconds(600))
    }
  }
}
