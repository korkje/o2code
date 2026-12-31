import O2Core
import SwiftUI
import T3Kit

/// Installing what a provider runs on.
struct InstallSection: View {
  let server: Server
  let row: Row
  let provider: Provider
  private var store: Store { .shared }

  var body: some View {
    let installation = store.installs[store.key(server, row.id)]
    if provider.canInstall, let installation {
      let name = Driver.named(row.driver)?.label ?? row.driver
      let action = installation.action(provider, name: name)
      if action != nil || installation.isActive || installation.canRemove || installation.phase == "failed" {
        Section("Install") {
          if let progress = installation.progress(name) {
            HStack {
              ProgressView(value: installation.fraction) { Text(progress) }
              if let operation = installation.operationID {
                Button("Cancel") { send("provider.install.cancel", ["instanceId": .string(row.id), "operationId": .string(operation)]) }
              }
            }
          }
          if let action {
            LabeledContent {
              Button(action) { send("provider.install.start", ["instanceId": .string(row.id)]) }
            } label: {
              Titled(name, installation.note(provider, machine: server.name))
            }
          }
          if !installation.isActive, let message = installation.message {
            Label(message, systemImage: installation.phase == "failed" ? "exclamationmark.triangle" : "info.circle").textSelection(.enabled)
          }
          if installation.canRemove, !installation.isActive {
            Button("Remove Installation…", role: .destructive) {
              store.confirmation = Confirmation(
                title: "Remove the installed \(name)?", message: "T3 Code deletes the copy it installed on \(server.name).",
                action: "Remove"
              ) {
                await run("provider.install.remove", ["instanceId": .string(row.id)])
              }
            }
          }
        }
        .disabled(server.status != .online)
      }
    }
  }

  private func send(_ method: String, _ payload: JSON) { Task { await run(method, payload) } }

  private func run(_ method: String, _ payload: JSON) async {
    if let state = await store.call(server, method, payload, limit: .seconds(120)) { store.installs[store.key(server, row.id)] = Installation(state) }
  }
}

/// Who a provider is signed in as, and T3's own steps to sign in.
struct AccountSection: View {
  let server: Server
  let row: Row
  let provider: Provider
  @Environment(AppModel.self) private var model
  @Environment(\.openURL) private var openURL
  @State private var response = ""
  @State private var fields: [String: String] = [:]
  private var store: Store { .shared }
  private var key: String { store.key(server, row.id) }

  var body: some View {
    let signIn = store.signIns[key]
    Section("Account") {
      LabeledContent {
        if SignIn.isSignedIn(provider, signIn), let email = provider.authEmail { Text(email).textSelection(.enabled) }
      } label: {
        Titled(SignIn.status(provider, name: row.name, signIn), message(signIn))
      }
      if let signIn, signIn.isActive {
        steps(signIn)
        Button("Cancel Sign-In") {
          if let flow = signIn.flowID { send("provider.auth.cancel", ["instanceId": .string(row.id), "flowId": .string(flow)]) }
        }
      } else if provider.canAuthenticate, provider.installed, !SignIn.signsInOutside(provider, signIn) {
        buttons(signIn)
      }
      if signIn?.hasRefusedURL == true {
        Label("This sign-in link is not a web address, so it was not opened.", systemImage: "exclamationmark.shield")
      }
    }
    .disabled(server.status != .online)
    .onChange(of: signIn?.flowID) { forget() }
    .onDisappear { forget() }
  }

  private func forget() {
    response = ""
    fields = [:]
  }

  private func message(_ signIn: SignIn?) -> String? {
    guard let signIn, signIn.phase == "failed" || signIn.phase == "waiting" || signIn.phase == "verifying" else { return nil }
    return signIn.message ?? (signIn.phase == "failed" ? "Provider sign-in failed. Try again." : nil)
  }

  @ViewBuilder private func buttons(_ signIn: SignIn?) -> some View {
    let signedIn = SignIn.isSignedIn(provider, signIn)
    let methods = signIn?.methods ?? []
    let title = signedIn ? "Switch Account" : signIn?.phase == "failed" ? "Retry Sign-In" : "Sign In"
    HStack {
      if methods.count > 1 {
        Menu(title) {
          ForEach(methods) { method in
            Button([method.name, method.accountEmail].compactMap(\.self).joined(separator: " · ")) { start(method.id) }
              .help(method.note ?? "")
          }
        }
        .fixedSize().accessibilityLabel("Sign in with")
      } else {
        Button(title) { start(methods.first?.id) }
      }
      Spacer()
      if signedIn {
        if provider.canLogout {
          Button("Sign Out…", role: .destructive) { signOut() }
        }
      }
    }
    if let blocked = SignIn.signOutBlocked(provider) { Text(blocked).font(.callout).foregroundStyle(.secondary) }
    ForEach(methods.filter(\.canRemove)) { method in
      LabeledContent {
        Button("Remove") { send("provider.auth.removeMethod", ["instanceId": .string(row.id), "methodId": .string(method.id)]) }
      } label: {
        Titled(method.name, method.accountEmail ?? method.note)
      }
    }
  }

  @ViewBuilder private func steps(_ signIn: SignIn) -> some View {
    switch signIn.step {
    case .browser(let id, let url, let consent, let acceptsCallback, let takesCode):
      browser(url ?? signIn.url, consent: consent ? (signIn.flowID, id) : nil)
      if acceptsCallback { callback(signIn, code: takesCode || row.driver == "claudeAgent") }
    case .deviceCode(_, let url, let code):
      LabeledContent {
        Button("Copy Code") { copyText(code) }
      } label: {
        Text("Enter code \(code) in your browser.").textSelection(.enabled)
      }
      browser(url ?? signIn.url, consent: nil)
    case .terminal(let id, let output):
      ScrollView {
        Text(output).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
      }
      // Follows new output, while output shorter than the box still starts at its top.
      .defaultScrollAnchor(.bottom, for: .initialOffset).defaultScrollAnchor(.bottom, for: .sizeChanges)
      .frame(height: 140)
      HStack {
        SecureField("Response", text: $response, prompt: Text("Type a response"))
          .labelsHidden().onSubmit { reply(signIn, id, terminal: true) }
        Button("Send") { reply(signIn, id, terminal: true) }
      }
    case .credentials(let id, let list):
      ForEach(list) { field in
        if field.secret {
          SecureField(field.label, text: binding(field.name))
        } else {
          TextField(field.label, text: binding(field.name))
        }
      }
      Button("Continue") { reply(signIn, id, credentials: list) }.disabled(list.contains { fields[$0.name, default: ""].isEmpty })
    case .plaintextStorage(let id):
      let name = Driver.named(row.driver)?.label ?? row.name
      Text("\(name) found no system keychain on \(server.name). It can save your sign-in in a file there without encryption. Anyone who can read your files could use it.")
      HStack {
        Button("Save in a File") { respond(signIn, id, ["type": "plaintextStorage", "allow": true]) }
        Button("Don’t Save") { respond(signIn, id, ["type": "plaintextStorage", "allow": false]) }
      }
    case nil:
      if let url = signIn.url {
        browser(url, consent: nil)
        callback(signIn, code: row.driver == "claudeAgent")
      } else {
        HStack {
          ProgressView().controlSize(.small)
          Text("Starting sign-in…")
        }
      }
    }
  }

  @ViewBuilder private func browser(_ url: URL?, consent: (flow: String?, interaction: String)?) -> some View {
    if let url {
      HStack {
        Button("Open Sign-In Page", systemImage: "arrow.up.forward.square") {
          Task {
            if let consent, let flow = consent.flow {
              await run("provider.auth.respond", [
                "instanceId": .string(row.id), "flowId": .string(flow), "interactionId": .string(consent.interaction),
                "response": ["type": "browser", "action": "accept"],
              ])
              guard store.failure == nil else { return }
            }
            openURL(url)
          }
        }
        Button("Copy Sign-In Link") { copyText(url.absoluteString) }
      }
      Text("Waiting for you to finish in your browser…").foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func callback(_ signIn: SignIn, code: Bool) -> some View {
    let title = code ? "Paste the code" : "If the final localhost page does not load, paste its full URL here."
    VStack(alignment: .leading, spacing: 6) {
      Text(title)
      HStack {
        // Both carry a secret of the sign-in, so neither is shown.
        SecureField(title, text: $response, prompt: Text(code ? "Code" : "http://localhost…"))
          .labelsHidden().onSubmit { complete(signIn) }
        Button("Continue") { complete(signIn) }.disabled(response.isEmpty)
      }
    }
  }

  private func binding(_ name: String) -> Binding<String> {
    Binding(get: { fields[name, default: ""] }, set: { fields[name] = $0 })
  }

  private func complete(_ signIn: SignIn) {
    let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
    response = ""
    guard !text.isEmpty, let flow = signIn.flowID else { return }
    send("provider.auth.complete", ["instanceId": .string(row.id), "flowId": .string(flow), "callbackUrl": .string(text)], secret: true)
  }

  private func reply(_ signIn: SignIn, _ id: String, terminal: Bool) {
    let text = response
    response = ""
    respond(signIn, id, ["type": "terminal", "data": .string(text + "\r")])
  }

  private func reply(_ signIn: SignIn, _ id: String, credentials list: [SignIn.CredentialField]) {
    let values = JSON.object(Dictionary(uniqueKeysWithValues: list.map { ($0.name, .string(fields[$0.name, default: ""])) }))
    fields = [:]
    respond(signIn, id, ["type": "credentials", "values": values])
  }

  private func respond(_ signIn: SignIn, _ interaction: String, _ response: JSON) {
    guard let flow = signIn.flowID else { return }
    send(
      "provider.auth.respond",
      ["instanceId": .string(row.id), "flowId": .string(flow), "interactionId": .string(interaction), "response": response], secret: true)
  }

  private func start(_ method: String?) {
    // A browser on the machine that signs in can reach it back by itself.
    var payload: JSON = ["instanceId": .string(row.id), "callbackMode": server.id == model.localServer?.id ? "server" : "client"]
    if let method { payload = payload.with("methodId", .string(method)) }
    send("provider.auth.start", payload)
  }

  private func signOut() {
    let note = SignIn.signOutNote(provider, machine: server.name)
    store.confirmation = Confirmation(
      title: "Sign out of \(row.name) on \(server.name)?",
      message: note ?? "This stops running threads that share this sign-in. Thread history is kept.", action: "Sign Out"
    ) {
      await run("provider.auth.logout", ["instanceId": .string(row.id)])
    }
  }

  private func send(_ method: String, _ payload: JSON, secret: Bool = false) { Task { await run(method, payload, secret: secret) } }

  private func run(_ method: String, _ payload: JSON, secret: Bool = false) async {
    if let state = await store.call(server, method, payload, limit: .seconds(120), secret: secret), state["phase"] != nil {
      store.signIns[key] = SignIn(state)
    }
  }
}
