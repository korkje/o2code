import O2Core
import SwiftUI
import T3Kit

/// What the person has chosen for a link, in its sheet.
@Observable final class LinkForm: Identifiable {
  /// The machine that gets the link.
  let server: Server.ID
  /// The machine it links to.
  var target: Server.ID?
  /// T3 starts a new link on the level that asks first.
  var access = LinkAccess(RuntimeMode.askFirst)
  var isLinking = false
  var problem: String?
  /// For a test run only: the one address to use.
  var address: String?
  /// Set when an agent asked for the link, and its request is what gets answered.
  let request: LinkRequest?
  /// Needed for an address this app knows nothing of. It lives only here and in the answer.
  var code = ""

  /// With `link` it is linked again, which is how T3 changes its access.
  init(server: Server.ID, link: PeerLink? = nil, model: AppModel) {
    self.server = server
    request = nil
    let others = Self.candidates(for: server, model)
    if let link {
      target = others.first { $0.environmentId == link.environmentId }?.id
      access = link.access
    } else if others.count == 1 {
      target = others[0].id
    }
  }

  init(server: Server.ID, request: LinkRequest, model: AppModel) {
    self.server = server
    self.request = request
    access = request.access
    guard request.url == nil else { return }
    let others = Self.candidates(for: server, model)
    if let id = request.environmentId {
      target = others.first { $0.environmentId == id }?.id
    } else if let hint = request.hint {
      target = others.compactMap { other in LinkRequest.rank(other.name, hint: hint).map { (id: other.id, rank: $0) } }.min { $0.rank < $1.rank }?.id
    }
  }

  /// The other machines this app knows.
  static func candidates(for server: Server.ID, _ model: AppModel) -> [Server] {
    let own = model.server(server)?.environmentId
    return model.servers.filter { $0.id != server && $0.environmentId != nil && $0.environmentId != own }
  }
}

/// Each machine's links to other machines, as T3 lists them under its environments.
struct LinkedMachinesPane: View {
  @Environment(AppModel.self) private var model

  /// The machines that can link. One that has not said yet what it can do is listed too.
  private var machines: [Server] {
    model.servers.filter { $0.capabilities == .null || $0.capabilities["peerLinks"]?.bool == true }
  }

  var body: some View {
    @Bindable var store = HandoffStore.shared
    Group {
      if machines.isEmpty {
        ContentUnavailableView(
          "No Machine Can Link", systemImage: "link",
          description: Text(
            model.servers.isEmpty ? "Connect one under Machines." : "Update T3 Code on your machines to link them to each other."))
      } else {
        Form {
          ForEach(machines) { server in
            Section(machines.count > 1 ? "Linked from \(server.name)" : "Linked Machines") {
              LinkRows(server: server)
            }
          }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
      }
    }
    .background {
      // Listing again each time the pane shows: links made elsewhere are not announced.
      ForEach(machines) { server in
        Color.clear.task(id: "\(server.connection.map(ObjectIdentifier.init).debugDescription) \(server.status == .online)") {
          if server.status == .online { await store.readLinks(server) }
        }
      }
    }
    .task(id: model.foundSetting) { if model.foundSetting == "linked-environments" { model.foundSetting = nil } }
    .sheet(item: $store.linkForm) { LinkSheet(form: $0).environment(model) }
    .confirmationDialog(
      "Forget \(store.forgetting?.label ?? "")?",
      isPresented: Binding(get: { store.forgetting != nil }, set: { if !$0 { store.forgetting = nil } }), presenting: store.forgetting
    ) { forget in
      Button("Forget", role: .destructive) { Task { await store.forget(forget, in: model) } }
    } message: { forget in
      Text("Agents here stop working there, and their session on \(forget.label) ends too if it answers.")
    }
    .onDisappear { (store.linkForm, store.forgetting) = (nil, nil) }
  }
}

/// The rows of one machine's section.
private struct LinkRows: View {
  @Environment(AppModel.self) private var model
  let server: Server

  var body: some View {
    let store = HandoffStore.shared
    let list = store.lists[server.id] ?? .loading
    if server.status == .connecting {
      busy("Connecting…")
    } else if server.status != .online {
      Label("\(server.name) is offline. Its links show once it is connected again.", systemImage: "wifi.slash").foregroundStyle(.secondary)
    } else {
      let off = store.linksOff[server.id]
      // With links off they can still be forgotten.
      if let off { Label(off, systemImage: "lock") }
      switch list {
      case .loading: busy("Loading linked machines…")
      case .failed(let message):
        LabeledContent {
          Button("Try Again") { Task { await store.readLinks(server) } }
        } label: {
          Text("Could not load linked machines")
          Text(message).textSelection(.enabled)
        }
      case .loaded(let links):
        if links.isEmpty, off == nil {
          VStack(alignment: .leading, spacing: 2) {
            Text("No linked machines")
            Text("Link another machine running T3 Code, such as a VPS, so agents here can launch and drive threads there.")
              .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        }
        ForEach(links) { LinkRow(server: server, link: $0, canChange: off == nil) }
        if off == nil { add }
      }
      if let notice = store.notices[server.id] {
        LabeledContent {
          Button("Dismiss") { store.notices[server.id] = nil }
        } label: {
          Label(notice, systemImage: "exclamationmark.triangle")
        }
      }
    }
  }

  private var add: some View {
    let others = LinkForm.candidates(for: server.id, model)
    return VStack(alignment: .leading, spacing: 4) {
      Button("Link Machine…", systemImage: "plus") { HandoffStore.shared.linkForm = LinkForm(server: server.id, model: model) }
        .disabled(others.isEmpty)
      if others.isEmpty {
        Text("Connect another machine under Machines to link it.").font(.callout).foregroundStyle(.secondary)
      }
    }
  }

  private func busy(_ text: String) -> some View {
    HStack(spacing: 8) {
      ProgressView().controlSize(.small)
      Text(text).foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
  }
}

private struct LinkRow: View {
  @Environment(AppModel.self) private var model
  let server: Server
  let link: PeerLink
  let canChange: Bool

  var body: some View {
    let store = HandoffStore.shared
    let health = link.health(now: .now)
    let forget = HandoffStore.Forget(server: server.id, environmentId: link.environmentId, label: link.label)
    // Changing the access takes a new code from that machine.
    let isConnected = LinkForm.candidates(for: server.id, model).contains { $0.environmentId == link.environmentId && $0.status == .online }
    LabeledContent {
      HStack {
        if canChange {
          Button("Change Access…") { store.linkForm = LinkForm(server: server.id, link: link, model: model) }
            .disabled(!isConnected)
            .help(isConnected ? "Link \(link.label) again with other access" : "Connect to \(link.label) under Machines to change its access")
            .accessibilityLabel("Change access to \(link.label)")
        }
        Button(store.forgettingNow.contains(forget) ? "Forgetting…" : "Forget…") { store.forgetting = forget }
          .disabled(store.forgettingNow.contains(forget))
          .accessibilityLabel("Forget \(link.label)")
      }
    } label: {
      Label {
        VStack(alignment: .leading, spacing: 2) {
          Text(link.label)
          Text(canChange ? "\(link.access.name) · \(health.text)" : link.access.name)
            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
          Text(link.urls.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            .help(link.urls.joined(separator: "\n"))
        }
      } icon: {
        Image(systemName: "desktopcomputer").foregroundStyle(canChange ? tint(health) : .secondary)
      }
    }
  }

  /// The words beside it say the same.
  private func tint(_ health: PeerLink.Health) -> Color {
    switch health {
    case .reachable(nil): .green
    case .reachable: .orange
    case .expired, .failing: .red
    case .unreachable: .secondary
    }
  }
}

/// T3's link dialog, for the machines this app is connected to: it makes the pairing code itself.
struct LinkSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @Bindable var form: LinkForm

  var body: some View {
    let store = HandoffStore.shared
    let source = model.server(form.server)?.name ?? "This machine"
    let target = model.server(form.target)
    let others = LinkForm.candidates(for: form.server, model)
    let isLinked = store.lists[form.server]?.links.contains { $0.environmentId == target?.environmentId } == true
    let blocked = target.flatMap { target in
      target.status != .online ? "Not connected to \(target.name) right now." : store.linksOff[target.id]
    }
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Link \(source) to \(target?.name ?? form.request?.host ?? "another machine")").font(.headline)
        Text(
          "Agents here can then launch, message and wait on threads there. It appears under Authorized clients in that machine’s Sharing & access, where it can be revoked."
        )
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if let address = form.request?.url {
        VStack(alignment: .leading, spacing: 6) {
          LabeledContent("Address") { Text(address).textSelection(.enabled) }
          SecureField("Pairing code", text: $form.code, prompt: Text("From Sharing & access on that machine")).textFieldStyle(.roundedBorder)
          Text("The agent gave this address. Make sure it is a machine you know.").font(.caption).foregroundStyle(.secondary)
        }
        .disabled(form.isLinking)
      } else {
        Picker("Machine", selection: $form.target) {
          if form.target == nil { Text("Choose a Machine").tag(Server.ID?.none) }
          ForEach(others) { Text($0.name).tag(Optional($0.id)) }
        }
        .fixedSize()
        .disabled(form.isLinking)
        if others.isEmpty { Text("Connect to the other machine under Settings first.").font(.callout).foregroundStyle(.secondary) }
      }
      if isLinked {
        Text(form.request == nil ? "Already linked. Linking again renews it with the access you pick." : "Already linked. The agent can use that link as it is.")
          .font(.callout).foregroundStyle(.secondary)
      }
      if form.request == nil || !isLinked { VStack(alignment: .leading, spacing: 6) {
        Picker("What agents here may do there", selection: $form.access) {
          ForEach(LinkAccess.choices, id: \.self) { Text($0.name).tag($0) }
        }
        .fixedSize()
        .disabled(form.isLinking)
        Text("\(form.access.detail) \(LinkAccess.limits)")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } }
      // The server's words say how to set it right, so they are shown whole.
      if let problem = blocked ?? form.problem {
        Label(problem, systemImage: "exclamationmark.triangle").font(.callout).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        if form.isLinking {
          ProgressView().controlSize(.small)
          Text("Linking…").font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(form.isLinking)
        Button(form.request != nil && isLinked ? "Use This Link" : "Link") {
          Task {
            guard let request = form.request else { return await store.makeLink(form, in: model) }
            if await store.answer(request, with: form, useExisting: isLinked, in: model) { dismiss() }
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(form.isLinking || (form.request?.url != nil ? form.code.allSatisfy(\.isWhitespace) : target == nil || blocked != nil && !(form.request != nil && isLinked)))
      }
    }
    .padding(20)
    .frame(width: 460)
    .interactiveDismissDisabled(form.isLinking)
    // What went wrong was about the other choice.
    .onChange(of: form.target) { form.problem = nil }
    .onDisappear { form.code = "" }
    .task { if form.request != nil, let server = model.server(form.server) { await store.readLinks(server) } }
  }
}
