import O2Core
import SwiftUI
import T3Kit
import UniformTypeIdentifiers

/// The message box below a thread and on the New Thread page.
package enum ComposerFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    register(&app)
    studio(&app)
    app.attachFile = { url, model in Draft.current(model).attach(url, model: model) }
    app.composer = { AnyView(ComposerView(isRunning: $0)) }
    app.discardDraft = Draft.discard
    app.messageField = { model in Draft.current(model).field }
    // A ; ends a step, so in the text it is written &semi.
    app.studioSteps["type"] = { value, window, _ in
      let value = value.replacing("&semi", with: ";")
      window.contentView?.first(PromptTextView.self)?.insertText(value, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    app.studioSteps["return"] = { _, window, _ in
      window.contentView?.first(PromptTextView.self)?.doCommand(by: #selector(NSResponder.insertNewline))
    }
  }
}

struct ComposerView: View {
  @Environment(AppModel.self) private var model
  let isRunning: Bool

  var body: some View {
    // The box itself stays when another thread is opened. Making it anew would take a frame or two.
    ComposerBox(isRunning: isRunning, draft: Draft.current(model))
  }
}

private struct ComposerBox: View {
  @Environment(AppModel.self) private var model
  let isRunning: Bool
  @Bindable var draft: Draft
  @State private var isTargeted = false
  @State private var isNarrow = false
  private static let threadType = UTType(exportedAs: "no.okal.o2code.thread")

  var body: some View {
    @Bindable var model = model
    VStack(alignment: .leading, spacing: 8) {
      QueueView(draft: draft).id(draft.key)
      if draft.editing != nil {
        HStack {
          Label("Editing Queued Message", systemImage: "pencil").foregroundStyle(.secondary)
          Spacer()
          Button("Cancel") { draft.cancelEdit(model) }.help("Keep the message as it was (Esc)")
        }.font(.callout).padding(.leading, 14).padding(.trailing, 8).padding(.top, 8)
      }
      Shelf(draft: draft).id(draft.key).disabled(draft.sending)
      PendingKeys(draft: draft).id(draft.key)
      PromptField(text: $model.draft, prompt: prompt) { Task { await draft.send(model) } }
        .padding(.horizontal, 14).padding(.top, draft.files.isEmpty && model.contexts.isEmpty && draft.keys.isEmpty ? 12 : 6)
        .popover(isPresented: $draft.stashOpen) { StashList(draft: draft) }
      if model.composingNew { StartOptions(draft: draft) }
      HStack(spacing: 0) {
        attachButton.disabled(model.server == nil || draft.sending)
        if !draft.stashes.isEmpty {
          let _ = draft.stashChanges
          Button("\(draft.stashes.count)", systemImage: "tray") { draft.stashOpen = true }
            .labelStyle(.titleAndIcon).fixedSize().help("Prompts you put away (⌘S)").accessibilityLabel("Stash, \(draft.stashes.count) prompts")
        }
        Spacer(minLength: 0)
        if !hidesMode {
          Button(model.mode.title, systemImage: model.mode.symbol) { draft.popup = "composer.mode" }
            .labelStyle(ComposerLabelStyle(isShort: isNarrow)).fixedSize().help("What the agent may do without asking")
            .accessibilityLabel("Permissions, \(model.mode.title)")
        }
        if model.isPlanning {
          Toggle("Plan", systemImage: "list.clipboard", isOn: $model.isPlanning)
            .labelStyle(ComposerLabelStyle(isShort: isNarrow)).fixedSize().help("It plans first, without changing files")
        }
        ModelButton(draft: draft)
        ForEach(Extensions.app.composerButtons.indices, id: \.self) { Extensions.app.composerButtons[$0]() }
        if let tokens = draft.compacting(model), !draft.isBlank(model) {
          Toggle(Tokens.short(tokens), systemImage: "arrow.down.right.and.arrow.up.left", isOn: Binding(get: { !draft.keepsHistory }, set: { draft.keepsHistory = !$0 }))
            .labelStyle(.titleAndIcon).fixedSize()
            .help(draft.keepsHistory ? "The agent reads all \(Tokens.short(tokens)) tokens of this conversation again. Click to sum it up first." : "This conversation is summed up before your message is sent, which saves reading \(Tokens.short(tokens)) tokens again. Click to keep all of it.")
            .accessibilityLabel("Sum up the conversation first")
        }
        sendButton
      }.padding(.horizontal, 8).padding(.bottom, 8)
    }
    .toggleStyle(ComposerToggleStyle()).buttonStyle(ComposerButtonStyle())
    .onGeometryChange(for: Bool.self) { $0.size.width < 460 } action: { isNarrow = $0 }
    .glassEffect(isTargeted ? .regular.tint(.accentColor.opacity(0.15)) : .regular, in: .rect(cornerRadius: 20))
    .onDrop(of: [.fileURL, .png, .tiff, Self.threadType], isTargeted: $isTargeted, perform: drop)
    .popover(isPresented: draft.popover("composer.mode")) { Permissions(draft: draft).frame(width: 260).padding() }
    .popover(isPresented: draft.popover("composer.effort")) {
      VStack(alignment: .leading) { Options(draft: draft, isOpen: true) }.toggleStyle(.switch).padding().frame(minWidth: 180)
    }
    .onChange(of: model.destination, initial: true) { _, _ in draft.appear(model) }
    .onChange(of: model.contexts) { _, _ in draft.anchor(model) }
    // The keyboard was in the terminal that just closed. Text in another field keeps it.
    .onChange(of: model.showsTerminal) { _, isOpen in
      if !isOpen, let field = draft.field, let window = field.window, !(window.firstResponder is NSTextView) { window.makeFirstResponder(field) }
    }
    .onChange(of: model.draft) { _, _ in draft.save(model) }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in draft.save(model, immediate: true) }
    .task(id: Followed(key: draft.key, connection: model.server?.connection.map(ObjectIdentifier.init))) { await follow(draft) }
    .task(id: model.folder) { await findBranch() }
    .task(id: [model.folder, model.choice?.agentId, draft.config?["environment"]?["environmentId"]?.string]) {
      await refreshCatalog()
    }
    .background { SentMessages(draft: draft).id(draft.key) }
    .sheet(item: $draft.adding) { sheet in
      AddSecretSheet(taken: sheet.taken) { name, value in Task { await draft.add(name, value: value, from: sheet, model) } }
    }
  }

  /// What is the same in every thread goes without saying, once it has started. The model menu always has it.
  private var hidesMode: Bool {
    guard !model.composingNew, let project = model.composerProject else { return false }
    return model.mode == model.server?.defaultMode(projectId: project.id)
  }

  private var attachButton: some View {
    Menu {
      Button("Files…", systemImage: "doc") { attach() }
      if draft.canStoreSecrets(model) { Button("Secret…", systemImage: "key") { draft.startAddingSecret(model) } }
      Divider()
      Toggle("Plan First", systemImage: "list.clipboard", isOn: Binding(get: { model.isPlanning }, set: { model.isPlanning = $0 }))
    } label: { Label("Add", systemImage: "plus").labelStyle(.iconOnly) }
      .menuStyle(.button).menuIndicator(.hidden).fixedSize().help("Add files and more")
  }

  private struct Followed: Hashable {
    var key: String
    var connection: ObjectIdentifier?
  }

  /// The draft is given, since another may be in the box by the time an answer comes.
  private func follow(_ draft: Draft) async {
    guard let server = model.server, let connection = server.connection else { return }
    do {
      let config = try await connection.call("server.getConfig")
      try Task.checkCancellation()
      Draft.storesSecrets[server.id] = config["pastedSecretFiles"] == true
      draft.config = config
      guard let thread = model.openThread else { return }
      try await connection.stream("orchestration.subscribePromptSuggestion", ["threadId": JSON(thread.id.id)]) { items in
        guard let last = items.last else { return }
        draft.suggestion = last["text"]?.string
      }
    } catch { draft.suggestion = nil }
  }

  /// Keep project commands and local skills available without doing a lookup on each keystroke.
  private func refreshCatalog() async {
    guard let connection = model.server?.connection, let agent = model.choice?.agentId,
      let folder = model.folder, let provider = draft.provider(agent) else { return }
    if let snapshot = provider["workspaceSnapshots"]?.array?.first(where: { $0["cwd"]?.string == folder }),
      let date = snapshot["checkedAt"]?.date, date.timeIntervalSinceNow > -300,
      snapshot["slashCommandsPending"] != true, snapshot["modelsPending"] != true { return }
    guard let result = try? await connection.call("server.refreshProviders", [
      "instanceId": JSON(agent), "cwd": JSON(folder), "workspaceSnapshotsOnDemand": true,
    ]), !Task.isCancelled, let update = result["providers"]?.array?.first(where: { $0["instanceId"]?.string == agent }),
      var config = draft.config?.object else { return }
    config["providers"] = .array(draft.providers.map { $0["instanceId"]?.string == agent ? update : $0 })
    draft.config = .object(config)
    if let field = draft.field, let kind = field.suggestions.trigger?.kind, kind == .skill || kind == .slash {
      field.suggestions.trigger = nil
      field.updateMenu()
    }
  }

  /// The branch a new worktree starts from when none is chosen.
  private func findBranch() async {
    guard model.composingNew, let folder = model.folder, let connection = model.server?.connection else { return }
    let reply = try? await connection.call("vcs.listRefs", ["cwd": JSON(folder)])
    guard model.folder == folder else { return }
    draft.refs = reply?["refs"]?.array ?? []
    draft.isRepo = reply?["isRepo"]?.bool
    draft.currentBranch = draft.refs.first { $0["current"] == true }?["name"]?.string
  }

  private func attach() {
    guard !AppModel.isStudio, let window = NSApp.keyWindow else { return }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = model.server?.isThisMac == true
    panel.beginSheetModal(for: window) { result in
      guard result == .OK, model.composerKey == draft.key else { return }
      for url in panel.urls { draft.attach(url, model: model) }
    }
  }

  /// Files and pictures dropped beside the text, or a thread dragged from the sidebar.
  private func drop(_ providers: [NSItemProvider]) -> Bool {
    guard model.server != nil, !draft.sending else { return false }
    if providers.contains(where: { $0.hasItemConformingToTypeIdentifier(Self.threadType.identifier) }) {
      guard let ref = model.dragged, ref != model.selectedThread?.ref,
        let environment = model.server(ref.server)?.environmentId,
        let thread = model.server(ref.server)?.shell.threads[ref.id] else { return false }
      let context = DraftContext.thread(ref.id, title: thread.title, environment: environment)
      draft.offsets[context.id] = draft.cursor
      model.attach(context)
      return true
    }
    for provider in providers {
      if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
          Task { @MainActor in
            if let url, model.composerKey == draft.key { draft.attach(url, model: model) }
          }
        }
      } else if let type = [UTType.png, .tiff].first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) {
        _ = provider.loadDataRepresentation(for: type) { data, _ in
          Task { @MainActor in
            guard let data, model.composerKey == draft.key else { return }
            draft.attach(FileInfo.temporary("Dropped image.\(type.preferredFilenameExtension ?? "png")"), data: data, model: model)
          }
        }
      }
    }
    return true
  }

  private var prompt: String {
    if draft.editing != nil { return "Change the queued message" }
    if model.server?.status != .online { return model.server == nil ? "Choose a machine or project" : "Offline — your draft stays here" }
    if let departure = model.selectedThread?.departure, departure.closesComposer {
      return "\(departure.state == .departing ? "Moving to" : "Continues on") \(departure.label)"
    }
    if !isRunning, !model.composingNew, model.contexts.isEmpty, draft.files.isEmpty, let suggestion = draft.suggestion { return suggestion }
    return "Ask anything. @ files, $ skills, / commands"
  }

  private var sendButton: some View {
    let saves = draft.editing != nil
    let stops = !saves && isRunning && draft.isBlank(model)
    let resumes = isRunning || stops ? nil : draft.resumable(model)
    let sumsUp = !isRunning && !saves && !draft.keepsHistory && draft.compacting(model) != nil
    let label = stops ? "Stop" : resumes != nil ? "Resume" : saves ? "Save" : isRunning ? (draft.queue ? "Queue" : "Steer") : sumsUp ? "Sum Up and Send" : "Send"
    let symbol = stops ? "stop.fill" : resumes != nil ? "play.fill" : saves ? "checkmark" : !isRunning ? "arrow.up" : draft.queue ? "text.badge.plus" : "arrow.turn.up.right"
    let isOther = Choices.shared.sendNeedsCommand(model.draft) ? "⇧⌘↩" : "⌘↩"
    let hint = stops || saves ? label : resumes != nil ? "Go on where the agent stopped"
      : isRunning ? (draft.queue ? "Send when the agent is done. ⌘-click or \(isOther) to steer it now." : "Send to the agent now. ⌘-click or \(isOther) to wait until it is done.") : label
    return Button {
      // With ⌘ it does the other of the two, as ⌘Return does.
      let isAlternate = isRunning && !saves && NSApp.currentEvent?.modifierFlags.contains(.command) == true
      if stops { model.stop() } else if let resumes { draft.resume(resumes, model) } else { Task { await draft.send(model, alternate: isAlternate) } }
    } label: {
      if draft.sending { ProgressView().controlSize(.mini).frame(width: 18, height: 18) }
      else {
        Image(systemName: symbol).contentTransition(.symbolEffect(.replace.offUp, options: .speed(2)))
          .font(.system(size: 13, weight: .bold)).frame(width: 18, height: 18)
      }
    }
    .buttonStyle(.glassProminent).buttonBorderShape(.circle).tint(stops ? .red : nil)
    .disabled(!stops && resumes == nil && !draft.canSend(model)).help(draft.secretBlock(model) ?? hint).accessibilityLabel(label)
    .contextMenu {
      if (model.composingNew || isRunning) && !saves {
        Button(model.composingNew ? "Start in Background" : draft.queue ? "Steer" : "Queue") {
          Task { await draft.send(model, alternate: true) }
        }.disabled(!draft.canSend(model))
      }
      if isRunning { Button("Stop") { model.stop() } }
    }.padding(.leading, 6)
  }
}

/// What the agent may do on its own.
struct Permissions: View {
  @Environment(AppModel.self) private var model
  @Bindable var draft: Draft

  var body: some View {
    @Bindable var model = model
    VStack(alignment: .leading, spacing: 8) {
      Text("Permissions").font(.caption.weight(.medium)).foregroundStyle(.secondary)
      Picker("Permissions", selection: $model.mode) {
        ForEach(RuntimeMode.allCases, id: \.self) { Image(systemName: $0.symbol).help($0.title).accessibilityLabel($0.title).tag($0) }
      }.pickerStyle(.segmented).labelsHidden()
      VStack(alignment: .leading, spacing: 2) {
        Text(model.mode.title)
        Text(model.mode.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// Apart from the box, so a streaming answer does not draw the box again.
private struct SentMessages: View {
  @Environment(AppModel.self) private var model
  let draft: Draft

  var body: some View {
    Color.clear.task(id: model.openThread?.detail.entries.last(where: Draft.isLinked)?.id) { await draft.remember(model) }
  }
}

/// The prompts that were put away, newest first.
private struct StashList: View {
  @Environment(AppModel.self) private var model
  let draft: Draft

  var body: some View {
    // Reading the count makes a removal draw the list again.
    let _ = draft.stashChanges
    ScrollView {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(draft.stashes.enumerated()), id: \.offset) { index, value in
          let title = title(value)
          HStack {
            Button { draft.stash(model, index: index) } label: {
              Text(title).lineLimit(2).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            Button("Delete \(title)", systemImage: "trash") { draft.discardStash(index) }.labelStyle(.iconOnly).help("Delete")
          }
        }
      }.padding(12).buttonStyle(.borderless)
    }.frame(width: 320, height: min(CGFloat(draft.stashes.count) * 38 + 24, 260))
  }

  private func title(_ value: JSON) -> String {
    let text = Message.readable(value["text"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.isEmpty { return String(text.prefix(200)) }
    return value["files"]?.array?.first?["name"]?.string ?? value["contexts"]?.array?.first?["label"]?.string ?? "Empty prompt"
  }
}

/// Just the symbol where the box is narrow.
private struct ComposerLabelStyle: LabelStyle {
  let isShort: Bool

  func makeBody(configuration: Configuration) -> some View {
    if isShort { configuration.icon } else { Label { configuration.title } icon: { configuration.icon }.labelStyle(.titleAndIcon) }
  }
}

/// Quiet text buttons that light up under the pointer.
private struct ComposerButtonStyle: ButtonStyle {
  var isOn = false
  @State private var isHovered = false
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
      .padding(.horizontal, 8).frame(height: 28)
      .background(.primary.opacity(configuration.isPressed ? 0.14 : isHovered && isEnabled ? 0.08 : 0), in: .capsule)
      .opacity(isEnabled ? 1 : 0.4)
      .contentShape(.capsule).onHover { isHovered = $0 }
  }
}

private struct ComposerToggleStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Button { configuration.isOn.toggle() } label: { configuration.label }
      .buttonStyle(ComposerButtonStyle(isOn: configuration.isOn))
      .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
  }
}

extension RuntimeMode {
  var title: String {
    switch self {
    case .askFirst: "Supervised"
    case .acceptEdits: "Auto-Accept Edits"
    case .auto: "Auto"
    case .fullAccess: "Full Access"
    }
  }

  var detail: String {
    switch self {
    case .askFirst: "Ask before commands and file changes."
    case .acceptEdits: "Approve edits by itself, ask before other actions."
    case .auto: "Agents that can approve routine actions, others still ask."
    case .fullAccess: "Allow commands and edits without asking."
    }
  }

  var symbol: String {
    switch self {
    case .askFirst: "hand.raised"
    case .acceptEdits: "pencil"
    case .auto: "wand.and.sparkles"
    case .fullAccess: "lock.open"
    }
  }
}

