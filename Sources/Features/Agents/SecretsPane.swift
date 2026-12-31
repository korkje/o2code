import O2Core
import SwiftUI
import T3Kit

/// The secrets a machine keeps, by name, and the secret providers it can read from.
struct SecretsPane: View {
  var body: some View {
    Frame { server in SecretsPage(server: server) }
  }
}

private struct SecretsPage: View {
  let server: Server
  private var store: Store { .shared }

  var body: some View {
    let settings = store.settings(of: server)
    let secrets = Secrets.saved(settings)
    Form {
      Section {
        if secrets.isEmpty {
          LabeledContent {} label: { Titled("No saved secrets", "Keys and passwords you give your agents show up here by name.") }
        }
        ForEach(secrets) { secret in
          LabeledContent {
            HStack {
              Button("Replace…") { store.sheet = .secret(secret) }
              Button("Remove…", role: .destructive) { remove(secret) }
            }
            .disabled(server.status != .online)
          } label: {
            Text(secret.name).monospaced()
            Text(secret.reference.map { "\(secret.owner) · \($0.path)" } ?? secret.owner)
          }
        }
        Menu("Add Secret for Agent") {
          ForEach(store.rows(of: server)) { row in
            Button(row.name) { store.sheet = .variable(provider: row.id, name: nil) }
          }
        }
        .fixedSize().disabled(server.status != .online)
      } header: {
        Text("Saved Secrets")
      } footer: {
        Text("Values stay on \(server.name) and are never shown. MCP server secrets are added with their server, under Tools.")
          .foregroundStyle(.secondary)
      }
      if store.configs[server.id]?["secretProviderSettings"]?.bool == true { Providers(server: server, settings: settings) }
    }
    .formStyle(.grouped).scrollContentBackground(.hidden)
  }

  private func remove(_ secret: SavedSecret) {
    store.confirmation = Confirmation(
      title: "Remove \(secret.name)?", message: "\(secret.owner) stops getting it. It can't be read back from \(server.name).",
      action: "Remove"
    ) {
      await store.update(server) { settings in
        Secrets.write(secret, value: nil, settings: settings).map { .init(patch: $0.patch, mutation: $0.mutation) }
      }
    }
  }
}

private struct Providers: View {
  let server: Server
  let settings: JSON
  private var store: Store { .shared }

  var body: some View {
    let providers = (settings["secretProviders"]?.object ?? [:]).sorted { $0.key < $1.key }
    Section {
      ForEach(providers, id: \.key) { id, provider in
        let label = provider["label"]?.string ?? id
        let isOnePassword = provider["kind"]?.string == "one_password"
        LabeledContent {
          HStack {
            if isOnePassword { Button("Edit…") { store.sheet = .secretProvider(id: id) } }
            Button("Remove…", role: .destructive) { remove(id, label) }
          }
          .disabled(server.status != .online)
        } label: {
          Titled(label, isOnePassword ? ["1Password", provider["config"]?["account"]?.string].compactMap(\.self).joined(separator: " · ") : "Set up by a newer version")
        }
      }
      Button("Add 1Password…", systemImage: "plus") { store.sheet = .secretProvider(id: nil) }
        .disabled(server.status != .online)
    } header: {
      Text("Secret Providers")
    } footer: {
      Text("Keep credentials in 1Password instead of saving them. \(server.name) reads them with the 1Password command line tool.")
        .foregroundStyle(.secondary)
    }
  }

  private func remove(_ id: String, _ label: String) {
    let uses = Secrets.uses(of: id, settings: settings)
    store.confirmation = Confirmation(
      title: "Remove \(label)?",
      message: (uses.isEmpty ? "Nothing reads from it." : "These lose their value: \(uses.joined(separator: ", ")).")
        + " Nothing changes in 1Password.",
      action: "Remove"
    ) {
      await store.update(server) { _ in .init(patch: ["secretProviders": [id: .null]]) }
    }
  }
}

/// Takes a new value for a secret. The old one is never read.
struct ReplaceSecretSheet: View {
  let server: Server
  let secret: SavedSecret
  @State private var value = ""
  @State private var problem: String?

  var body: some View {
    SheetForm(title: "Replace \(secret.name)", action: "Replace", canSave: !value.isEmpty, problem: problem, height: 230, save: save) {
      Section {
        SecureField("New value", text: $value, prompt: Text("Paste the secret"))
        Text("For \(secret.owner) on \(server.name).").foregroundStyle(.secondary)
      }
    }
    .onDisappear { value = "" }
  }

  private func save() async {
    let secret = secret
    let typed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    value = ""
    guard !typed.isEmpty else { return }
    let done = await Store.shared.update(server, secret: true) { settings in
      Secrets.write(secret, value: typed, settings: settings).map { .init(patch: $0.patch, mutation: $0.mutation) }
    }
    if done {
      Store.shared.sheet = nil
    } else {
      problem = "Could not save. Enter it again."
    }
  }
}

struct SecretProviderSheet: View {
  let server: Server
  let id: String?
  @State private var name = ""
  @State private var account = ""
  @State private var tried = false

  private var taken: Set<String> { Set(Store.shared.settings(of: server)["secretProviders"]?.object?.keys.map { $0 } ?? []) }
  private var problems: (name: String?, account: String?) {
    Secrets.providerProblems(name: name, account: account, editing: id != nil, taken: taken)
  }

  var body: some View {
    SheetForm(
      title: id == nil ? "Add 1Password" : "Edit Secret Provider", action: id == nil ? "Add" : "Save",
      problem: tried ? problems.name ?? problems.account : nil, height: 270, save: save
    ) {
      Section {
        TextField("Name", text: $name, prompt: Text("Personal"))
        TextField("1Password account", text: $account, prompt: Text("my.1password.com"))
        Text("The account shorthand, sign-in address or ID from “op account list”.").foregroundStyle(.secondary)
      }
    }
    .onAppear {
      guard let id, let provider = Store.shared.settings(of: server)["secretProviders"]?[id] else { return }
      name = provider["label"]?.string ?? ""
      account = provider["config"]?["account"]?.string ?? ""
    }
  }

  // The default button can keep the action it was first given, so this reads what is typed now.
  private func save() async {
    tried = true
    guard problems.name == nil, problems.account == nil else { return }
    let patch = Secrets.providerPatch(id: id ?? Secrets.providerID(name, taken: taken), name: name, account: account)
    if await Store.shared.update(server, { _ in .init(patch: patch) }) { Store.shared.sheet = nil }
  }
}
