import O2Core
import SwiftUI
import T3Kit

/// What each pane has around it: the choice of machine, what went wrong, and its sheets.
struct Frame<Content: View>: View {
  @Environment(AppModel.self) private var model
  @ViewBuilder let content: (Server) -> Content

  var body: some View {
    @Bindable var store = Store.shared
    let server = store.machine(model)
    VStack(spacing: 0) {
      if model.servers.count > 1 {
        HStack {
          Spacer()
          Picker("Machine", selection: Binding(
            get: { server?.id }, set: { store.scope = $0; store.selected = nil; store.project = nil })
          ) {
            ForEach(model.servers) { Text($0.name).tag(Optional($0.id)) }
          }
          .fixedSize()
        }
        .padding(.horizontal, 20).padding(.top, 10)
      }
      if let failure = store.failure {
        HStack(alignment: .firstTextBaseline) {
          // No fixed size: the window takes its least height from the panes, and fixed text would wrap to it at no width.
          Label(failure, systemImage: "exclamationmark.triangle").textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
          Button("Dismiss") { store.failure = nil }
        }
        .padding(.horizontal, 20).padding(.top, 10)
      }
      if let server {
        page(server)
      } else {
        ContentUnavailableView("No Machine Connected", systemImage: "desktopcomputer", description: Text("Connect one under Machines."))
          .frame(maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .task(id: server?.connection.map(ObjectIdentifier.init)) {
      if let server { await Store.shared.follow(server) }
    }
    .sheet(item: $store.sheet) { sheet in
      if let server { SheetContent(sheet: sheet, server: server).environment(model) }
    }
    .alert(
      store.confirmation?.title ?? "", isPresented: Binding(get: { store.confirmation != nil }, set: { if !$0 { store.confirmation = nil } }),
      presenting: store.confirmation
    ) { confirmation in
      Button(confirmation.action, role: .destructive) { Task { await confirmation.run() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text($0.message)
    }
    .onDisappear {
      Store.shared.failure = nil
      Store.shared.sheet = nil
    }
  }

  @ViewBuilder private func page(_ server: Server) -> some View {
    if Store.shared.configs[server.id] == nil {
      if case .offline = server.status {
        ContentUnavailableView("Offline", systemImage: "wifi.slash", description: Text("This shows once \(server.name) is connected. Trying again…"))
          .frame(maxHeight: .infinity)
      } else {
        ProgressView("Loading from \(server.name)…").frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    } else {
      VStack(alignment: .leading, spacing: 0) {
        if server.status != .online {
          Label("\(server.name) is offline. This is how it was last seen.", systemImage: "wifi.slash")
            .foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 10)
        }
        content(server)
      }
    }
  }
}

struct SheetContent: View {
  let sheet: Sheet
  let server: Server

  var body: some View {
    switch sheet {
    case .addAgent: AddAgentSheet(server: server)
    case .variable(let provider, let name): VariableSheet(server: server, provider: provider, original: name)
    case .model(let provider, let slug): CustomModelSheet(server: server, provider: provider, slug: slug)
    case .mcp(let mode): McpSheet(server: server, mode: mode)
    case .secret(let secret): ReplaceSecretSheet(server: server, secret: secret)
    case .secretProvider(let id): SecretProviderSheet(server: server, id: id)
    }
  }
}

/// A sheet's form with its buttons under it.
struct SheetForm<Content: View>: View {
  let title: String
  let action: String
  var canSave = true
  var problem: String?
  /// A grouped form has no height of its own, so a short one says how tall it is.
  var height: CGFloat = 420
  let save: () async -> Void
  @ViewBuilder let content: () -> Content
  @Environment(\.dismiss) private var dismiss
  @State private var isSaving = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(title).font(.headline).padding([.horizontal, .top], 20).accessibilityAddTraits(.isHeader)
      Form(content: content).formStyle(.grouped)
      HStack {
        if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
        Spacer()
        if isSaving { ProgressView().controlSize(.small) }
        Button("Cancel", role: .cancel) {
          Store.shared.sheet = nil
          dismiss()
        }
        .keyboardShortcut(.cancelAction)
        Button(action) {
          isSaving = true
          Task {
            await save()
            isSaving = false
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!canSave || isSaving)
      }
      .padding(20)
    }
    .frame(width: 480)
    .frame(minHeight: 200, idealHeight: height, maxHeight: 620)
  }
}

/// A title with a line under it, as the rows of a settings form have.
struct Titled: View {
  let title: String
  var note: String?

  init(_ title: String, _ note: String? = nil) {
    self.title = title
    self.note = note
  }

  var body: some View {
    Text(title)
    if let note { Text(note) }
  }
}

/// A field that saves when Return is pressed or the focus leaves.
struct CommitField: View {
  let title: String
  var note: String?
  var prompt = ""
  let value: String
  var lineLimit = 1
  /// The reason it was not taken, or nil.
  let commit: (String) -> String?
  @State private var text = ""
  @State private var problem: String?
  @FocusState private var isFocused: Bool

  var body: some View {
    LabeledContent {
      TextField(title, text: $text, prompt: Text(prompt), axis: lineLimit > 1 ? .vertical : .horizontal)
        .labelsHidden().lineLimit(1...lineLimit).multilineTextAlignment(.trailing)
        // A long path scrolls in its field rather than squeezing what the row says about it.
        .frame(maxWidth: 260)
        .focused($isFocused)
        .onSubmit { save() }
    } label: {
      Titled(title, problem ?? note)
    }
    .onChange(of: isFocused) { if !isFocused { save() } }
    .onChange(of: value, initial: true) { if !isFocused { text = value } }
    .onDisappear { save() }
  }

  private func save() {
    guard text != value else { return }
    problem = commit(text)
  }
}

/// A password the machine keeps: typed, sent and forgotten. It is never shown again.
struct SecretField: View {
  let title: String
  var note: String?
  var prompt = ""
  let isSaved: Bool
  let save: (String) async -> Bool
  let remove: (() async -> Void)?
  @State private var text = ""

  var body: some View {
    LabeledContent {
      HStack {
        SecureField(title, text: $text, prompt: Text(isSaved ? "Saved. Type to replace it." : prompt))
          .labelsHidden().onSubmit(send).frame(minWidth: 120, maxWidth: 260)
        if !text.isEmpty { Button("Save", action: send) }
        if isSaved, let remove { Button("Remove") { Task { await remove() } } }
      }
    } label: {
      Titled(title, note)
    }
    .onDisappear { text = "" }
  }

  private func send() {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    text = ""
    guard !value.isEmpty else { return }
    Task { _ = await save(value) }
  }
}

extension Summary.Tone {
  var symbol: String {
    switch self {
    case .good: "checkmark.circle.fill"
    case .warning: "exclamationmark.triangle.fill"
    case .danger: "xmark.octagon.fill"
    case .muted: "circle.dashed"
    }
  }

  var color: Color {
    switch self {
    case .good: .green
    case .warning: .orange
    case .danger: .red
    case .muted: .secondary
    }
  }
}

/// The logo of a kind of agent, or a plain symbol for one without.
struct AgentIcon: View {
  let driver: String
  var size = 20.0
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Group {
      if let image = IconSet.agent(driver, dark: scheme == .dark) {
        Image(nsImage: image).resizable().scaledToFit()
      } else {
        Image(systemName: "cpu").resizable().scaledToFit().foregroundStyle(.secondary)
      }
    }
    .frame(width: size, height: size).accessibilityHidden(true)
  }
}

/// Copies text that is safe to copy: a link, a code or a command.
@MainActor func copyText(_ text: String) {
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString(text, forType: .string)
}
