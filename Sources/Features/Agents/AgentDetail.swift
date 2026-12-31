import O2Core
import SwiftUI
import T3Kit

/// Everything about one provider.
struct AgentDetail: View {
  let server: Server
  let row: Row
  private var store: Store { .shared }

  var body: some View {
    let provider = store.provider(row.id, of: server)
    let enabled = Instances.isEnabled(row.instance)
    Group {
      ScrollViewReader { scroll in
        Form {
          Section {
            EnableSwitch(server: server, row: row, note: "Offer it in new threads.").id("general")
            CommitField(title: "Name", prompt: Driver.named(row.driver)?.label ?? row.driver, value: row.instance["displayName"]?.string ?? "") { name in
              Task { _ = await store.change(server, row.id) { Instances.setting($0, name: name) } }
              return nil
            }
            LabeledContent("ID") { Text(row.id).monospaced().textSelection(.enabled) }
            if Driver.named(row.driver) != nil { UsageSwitch(server: server, row: row) }
          } header: {
            // In the form, so it lines up with what is under it at every width.
            header(provider, enabled: enabled).textCase(nil).id("top")
          }
          if let provider, enabled {
            VersionSection(server: server, provider: provider)
            InstallSection(server: server, row: row, provider: provider)
            AccountSection(server: server, row: row, provider: provider)
          }
          if let driver = Driver.named(row.driver) {
            SetupSection(server: server, row: row, driver: driver, provider: provider)
            EnvironmentSection(server: server, row: row, driver: driver).id("environment")
          } else {
            Section { Text("This version of O2 Code doesn't know this agent. Its settings are kept as they are.") }
          }
          if let provider { ModelsSection(server: server, row: row, provider: provider).id("models") }
          Section {
            Button(row.isDefault ? "Reset to Defaults…" : "Remove Agent…", role: .destructive) { remove() }
              .disabled(server.status != .online || store.locked("providerInstances.\(row.id)", on: server) != nil || row.explicit == nil)
              .id("remove")
          }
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
    // Sign-in and installs are only asked about for a provider that is on.
    .task(id: "\(enabled) \(server.connection.map { "\(ObjectIdentifier($0))" } ?? "")") {
      if enabled { await store.followSignIn(server, row.id) }
    }
    .task(id: "\(enabled) \(provider?.canInstall == true) \(server.connection.map { "\(ObjectIdentifier($0))" } ?? "")") {
      if enabled, provider?.canInstall == true { await store.followInstall(server, row.id) }
    }
  }

  private func header(_ provider: Provider?, enabled: Bool) -> some View {
    let summary = enabled ? Status.summary(provider.map { Provider($0.json.with("enabled", true)) }) : Summary(headline: "Off")
    let tone = Status.tone(provider.map { Provider($0.json.with("enabled", true)) }, enabled: enabled)
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Button("Agents", systemImage: "chevron.backward") { store.selected = nil }
          .keyboardShortcut("[", modifiers: .command)
        Spacer()
        Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refresh(server, provider: row.id) } }
          .disabled(server.status != .online)
      }
      HStack(spacing: 10) {
        AgentIcon(driver: row.driver, size: 32)
        VStack(alignment: .leading, spacing: 2) {
          Text(row.name).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
          HStack(spacing: 4) {
            Image(systemName: tone.symbol).foregroundStyle(tone.color).imageScale(.small).accessibilityHidden(true)
            Text([summary.headline, provider?.authEmail].compactMap(\.self).joined(separator: " · ")).foregroundStyle(.secondary)
          }
        }
      }
      if let detail = summary.detail { Text(detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
    }
    .font(.body).foregroundStyle(.primary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.bottom, 4)
  }

  private func remove() {
    let prompt = Instances.removalPrompt(row)
    store.confirmation = Confirmation(title: prompt.question, message: prompt.consequence, action: row.isDefault ? "Reset" : "Remove") {
      let id = row.id
      let done = await store.update(server) { _ in .init(mutation: ["operation": "remove", "instanceId": .string(id)]) }
      if done, !row.isDefault { store.selected = nil }
    }
  }
}

/// Whether T3 Code may read what this provider has used. Usage asks once; this changes the answer.
private struct UsageSwitch: View {
  let server: Server
  let row: Row
  private var store: Store { .shared }

  var body: some View {
    let locked = store.locked("providerInstances.\(row.id)", on: server)
    Toggle(isOn: Binding(get: { row.instance["usageAccess"]?.string == "allowed" }, set: allow)) {
      Titled("Show in Usage", locked.map { "Managed by \($0)." } ?? Instances.usageNote(row.driver))
    }
    .toggleStyle(.switch)
    .disabled(locked != nil || server.status != .online)
    .accessibilityLabel("Show \(row.name) in Usage")
  }

  private func allow(_ on: Bool) {
    let id = row.id
    Task {
      let saved = await store.change(server, id) { $0.with("usageAccess", on ? "allowed" : "denied") }
      // An older server saves the provider without the field it doesn't know.
      if saved, let instance = store.settings(of: server)["providerInstances"]?[id], instance["usageAccess"] == nil {
        store.failure = "This environment does not support this setting. Update T3 Code on it."
      }
    }
  }
}

private struct VersionSection: View {
  let server: Server
  let provider: Provider
  private var store: Store { .shared }

  var body: some View {
    let version = Status.version(provider, enabled: true)
    let required = provider.updateRequired
    if version.advisory != nil || version.progress != nil || version.problem != nil || version.restartNotice != nil || !required.isEmpty {
      Section("Version") {
        if let advisory = version.advisory {
          Label {
            Titled(advisory.title, advisory.detail)
          } icon: {
            Image(systemName: advisory.isStrong ? "exclamationmark.triangle" : "arrow.up.circle")
          }
        }
        if let progress = version.progress {
          HStack {
            ProgressView().controlSize(.small)
            Text(progress)
          }
        } else if let run = version.run {
          Button(run.label) { update(run.targetVersion) }.disabled(server.status != .online)
        } else if let command = version.advisory?.updateCommand {
          LabeledContent {
            Button("Copy Command") { copyText(command) }
          } label: {
            Titled(command, "Run it on \(server.name).")
          }
        }
        if let problem = version.problem { Label(problem, systemImage: "exclamationmark.triangle").textSelection(.enabled) }
        if let notice = version.restartNotice { Label(notice, systemImage: "arrow.clockwise") }
        ForEach(required, id: \.name) { model in
          Label("\(model.name) needs version \(model.version) or newer.", systemImage: "lock")
        }
      }
    }
  }

  private func update(_ target: String?) {
    var payload: JSON = ["provider": .string(provider.driver), "instanceId": .string(provider.id)]
    if let target { payload = payload.with("targetVersion", .string(target)) }
    Task { await store.call(server, "server.updateProvider", payload, limit: .seconds(600)) }
  }
}

private struct SetupSection: View {
  let server: Server
  let row: Row
  let driver: Driver
  let provider: Provider?
  private var store: Store { .shared }

  var body: some View {
    let instance = row.instance
    let config = instance["config"]
    let managed = driver.id == "codex" && config?["setupMode"]?.string == "managed"
    let fields = managed ? [] : driver.fields(for: config)
    // Said only of a problem the Install button doesn't already fix, so never of an agent that is off.
    let tone = Status.tone(provider, enabled: Instances.isEnabled(instance))
    let missing = (tone == .warning || tone == .danger) && provider?.canInstall != true
      ? Instances.missingProgram(provider, instance: instance) : nil
    if !fields.isEmpty || driver.signInKey != nil || missing != nil {
      Section("Setup") {
        if let missing {
          Label {
            Titled(missing.title, missing.detail)
          } icon: {
            Image(systemName: "exclamationmark.triangle")
          }
          if let command = missing.install {
            LabeledContent {
              Button("Copy Command") { copyText(command) }
            } label: {
              Text(command).monospaced().textSelection(.enabled)
            }
          }
        }
        ForEach(fields) { field in
          view(field, config: config).disabled(server.status != .online)
        }
        if let key = driver.signInKey { signInKey(key).disabled(server.status != .online) }
      }
    }
  }

  @ViewBuilder private func view(_ field: Field, config: JSON?) -> some View {
    let value = driver.value(of: field.key, in: config)
    switch field.kind {
    case .text:
      CommitField(title: field.title, note: field.note, prompt: field.placeholder, value: value) { text in
        guard Driver.config(config, setting: field, to: text) != nil else { return field.note ?? "Enter another value." }
        set(field, text)
        return nil
      }
    case .lines:
      let lines = (config?[field.key]?.array ?? []).compactMap(\.string).joined(separator: "\n")
      CommitField(title: field.title, note: field.note, value: lines, lineLimit: 5) { text in
        let list = text.split(separator: "\n").map { JSON.string(String($0)) }
        Task {
          _ = await store.change(server, row.id) { instance in
            instance.with("config", (instance["config"] ?? [:]).with(field.key, list.isEmpty ? nil : .array(list)))
          }
        }
        return nil
      }
    case .password:
      SecretField(
        title: field.title, note: field.note, prompt: field.placeholder, isSaved: Secrets.isStored(config?[field.key]),
        save: { text in await store.change(server, row.id) { Instances.setting($0, field: field, to: text) } },
        remove: { _ = await store.change(server, row.id) { Instances.setting($0, field: field, to: "") } })
    case .choice(let choices):
      Picker(selection: Binding(get: { value }, set: { set(field, $0) })) {
        ForEach(choices, id: \.value) { Text($0.label).tag($0.value) }
        // A choice from a newer version stays until another is picked.
        if !choices.contains(where: { $0.value == value }) { Text(value).tag(value) }
      } label: {
        Titled(field.title, field.note)
      }
    }
  }

  private func set(_ field: Field, _ text: String) {
    Task { _ = await store.change(server, row.id) { Instances.setting($0, field: field, to: text) } }
  }

  private func signInKey(_ key: SignInKey) -> some View {
    let saved = Variable.list(row.instance).first { $0.name == key.name }
    return SecretField(
      title: key.title, note: key.note, prompt: key.placeholder, isSaved: saved.map { $0.redacted || Secrets.isStored($0.value) } ?? false,
      save: { text in
        await store.change(server, row.id) { Variables.instance($0, with: Variables.settingKey(Variable.list($0), name: key.name, to: text)) }
      },
      remove: {
        _ = await store.change(server, row.id) { Variables.instance($0, with: Variables.settingKey(Variable.list($0), name: key.name, to: "")) }
      })
  }
}

private struct EnvironmentSection: View {
  let server: Server
  let row: Row
  let driver: Driver
  private var store: Store { .shared }

  var body: some View {
    let variables = Variable.list(row.instance).filter { $0.name != driver.signInKey?.name }
    Section("Environment Variables") {
      ForEach(variables) { variable in
        LabeledContent {
          HStack {
            if variable.sensitive {
              Label(variable.reference.map { "From \($0)" } ?? "Secret", systemImage: "lock").foregroundStyle(.secondary).lineLimit(1)
            } else {
              Text(variable.value.string ?? "").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Button("Edit…") { store.sheet = .variable(provider: row.id, name: variable.name) }
            Button("Remove", systemImage: "trash") { remove(variable.name) }.labelStyle(.iconOnly).help("Remove \(variable.name)")
          }
          .disabled(server.status != .online)
        } label: {
          Text(variable.name).monospaced()
        }
      }
      Button("Add Variable…", systemImage: "plus") { store.sheet = .variable(provider: row.id, name: nil) }
        .disabled(server.status != .online)
    }
  }

  private func remove(_ name: String) {
    Task {
      _ = await store.change(server, row.id) { instance in
        Variables.instance(instance, with: Variable.list(instance).filter { $0.name != name })
      }
    }
  }
}

/// Adds or changes one variable.
struct VariableSheet: View {
  let server: Server
  let provider: String
  let original: String?
  @State private var name = ""
  @State private var value = ""
  @State private var sensitive = true
  @State private var replaced = false
  @State private var isStored = false
  @State private var problem: String?

  var body: some View {
    SheetForm(
      title: original == nil ? "Add Variable" : "Edit Variable", action: original == nil ? "Add" : "Save",
      canSave: !name.isEmpty && (original != nil || !value.isEmpty), problem: problem, height: 300, save: save
    ) {
      TextField("Name", text: $name, prompt: Text("API_BASE_URL")).disabled(isStored && value.isEmpty)
      Toggle("Secret", isOn: $sensitive).disabled(isStored && value.isEmpty)
      if sensitive {
        SecureField("Value", text: $value, prompt: Text(isStored ? "Saved. Type to replace it." : "Value"))
      } else {
        TextField("Value", text: $value, prompt: Text("Value"))
      }
    }
    .onAppear {
      guard let original, let row = Store.shared.row(provider, of: server),
        let variable = Variable.list(row.instance).first(where: { $0.name == original })
      else { return }
      name = variable.name
      sensitive = variable.sensitive
      isStored = variable.redacted
      if !variable.sensitive { value = variable.value.string ?? "" }
    }
    .onDisappear { value = "" }
  }

  private func save() async {
    let name = name
    // A secret left empty keeps the stored one.
    let typed: String? = sensitive && value.isEmpty && isStored ? nil : value
    var issue: Variables.Issue?
    let fields = Set([Driver.named(Store.shared.row(provider, of: server)?.driver ?? "")?.signInKey?.name].compactMap(\.self))
    if let row = Store.shared.row(provider, of: server),
      case .failure(let found) = Variables.edit(
        Variable.list(row.instance), original: original, name: name, value: typed, sensitive: sensitive, fieldNames: fields)
    {
      problem = found.text
      return
    }
    let done = await Store.shared.change(server, provider) { instance in
      switch Variables.edit(
        Variable.list(instance), original: original, name: name, value: typed, sensitive: sensitive, fieldNames: fields)
      {
      case .success(let list): return Variables.instance(instance, with: list)
      case .failure(let found):
        issue = found
        return nil
      }
    }
    if done {
      value = ""
      Store.shared.sheet = nil
    } else {
      problem = issue?.text ?? "Could not save. Try again."
    }
  }
}
