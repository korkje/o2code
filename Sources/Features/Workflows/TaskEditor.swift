import AppKit
import O2Core
import SwiftUI
import T3Kit

/// Making or changing a scheduled task.
struct TaskEditor: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @Bindable var editor: EditorModel

  var body: some View {
    VStack(spacing: 0) {
      if let server = model.server(editor.serverId) {
        form(server, Automations.shared.feed(server.id))
      } else {
        ContentUnavailableView("Server Removed", systemImage: "desktopcomputer").frame(maxHeight: .infinity)
        Button("Close") { dismiss() }.padding()
      }
    }
    .frame(width: 580, height: 640)
    .onChange(of: editor.isDone) { if editor.isDone { dismiss() } }
  }

  private func form(_ server: Server, _ feed: Feed) -> some View {
    let saved = editor.saved(on: feed)
    return VStack(spacing: 0) {
      Form {
        SwiftUI.Section {
          Picker("Runs on", selection: Binding(get: { server.id }, set: { id in model.server(id).map { editor.move(to: $0, model: model) } })) {
            ForEach(model.servers.filter { $0.status == .online || $0.id == server.id }) { Text($0.name).tag($0.id) }
          }
          .disabled(editor.task != nil)
          TextField("Name", text: $editor.draft.title, prompt: Text("e.g. Check for Sentry issues"))
        } header: {
          Text(editor.task == nil ? "New Task" : "Edit Task")
          Text("Run a prompt automatically on an interval, at a fixed time, once at a set date, or when a webhook is called.")
            .font(.callout).foregroundStyle(.secondary)
        }
        DestinationSection(editor: editor, server: server, feed: feed)
        WorkspaceSection(editor: editor, server: server)
        SwiftUI.Section("Prompt") {
          TextEditor(text: $editor.draft.prompt)
            .font(.body).scrollContentBackground(.hidden).frame(minHeight: 80)
            .accessibilityLabel("Prompt")
            .overlay(alignment: .topLeading) {
              if editor.draft.prompt.isEmpty {
                Text("What should the agent do each time this runs?").foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
              }
            }
          ModelRows(editor: editor, server: server)
        }
        ScheduleSection(editor: editor, server: server, feed: feed, saved: saved)
        SwiftUI.Section {
          if feed.abilities.gateScripts, editor.draft.kind != .webhook {
            // The script is in monospace, its label is not.
            TextField(text: $editor.draft.gateScript, prompt: Text(#"test -n "$(git status --porcelain)""#), axis: .vertical) {
              Text("Gate script").font(.body)
            }
              .font(.body.monospaced()).autocorrectionDisabled().lineLimit(1...6)
            Text("Optional. Runs before each scheduled run. The agent starts only if it exits 0.").font(.caption).foregroundStyle(.secondary)
          }
          Toggle("Enabled", isOn: $editor.draft.enabled)
          Text("Disabled tasks stay saved but do not run.").font(.caption).foregroundStyle(.secondary)
        }
      }
      .formStyle(.grouped)
      .disabled(editor.isSaving)
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        if server.status != .online {
          Label("Reconnect \(server.name) before saving.", systemImage: "wifi.slash").foregroundStyle(.red)
        }
        if let error = editor.error {
          Label("\(error.title): \(error.text)", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        HStack {
          if editor.isSaving { ProgressView().controlSize(.small) }
          Spacer()
          Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
          Button(editor.task == nil ? "Create Task" : "Save Task") { Task { await editor.save(on: server, feed: feed) } }
            .keyboardShortcut(.defaultAction)
            .disabled(editor.isSaving || server.status != .online || feed.schedules != .ready)
        }
      }
      .padding(16)
    }
  }
}

/// Where each run's prompt goes.
private struct DestinationSection: View {
  @Bindable var editor: EditorModel
  let server: Server
  let feed: Feed

  static let modes = [
    ("new_thread", "New thread each run"), ("continue", "One thread, continuing the conversation"),
    ("fresh_session", "One thread, fresh session each run"),
  ]

  var body: some View {
    let draft = editor.draft
    SwiftUI.Section("Destination") {
      Picker("Mode", selection: Binding(
        get: { draft.threadMode },
        set: { mode in
          if mode == "new_thread" { editor.draft.unbindThread() }
          editor.draft.threadMode = mode
        })
      ) {
        ForEach(Self.modes, id: \.0) { Text($0.1).tag($0.0) }
        if !Self.modes.contains(where: { $0.0 == draft.threadMode }) { Text(draft.threadMode).tag(draft.threadMode) }
      }
      // Without thread modes there is no way back to a new thread each run, so it stays as it is.
      .disabled(!feed.abilities.threadModes)
      if draft.threadMode != "new_thread" {
        Picker("Thread", selection: $editor.draft.threadId) {
          Text("Started by the first run").tag("")
          ForEach(
            TaskDraft.destinations(
              Array(server.shell.threads.values), project: draft.projectId, current: draft.threadId, query: ""
            ).prefix(60), id: \.id
          ) { Text($0.title).lineLimit(1).tag($0.id) }
        }
        .disabled(!feed.abilities.threadModes)
      }
      Text(explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if draft.threadMode == "continue", feed.abilities.sendMode {
        Picker("Delivery", selection: $editor.draft.sendMode) {
          Text("Queue").tag("queue")
          Text("Steer or start").tag("auto")
        }
        Text(
          draft.sendMode == "queue"
            ? "Waits for the current turn to finish, then starts a new turn."
            : "Steers the current turn when it can take new input. Otherwise works like Queue, which starts a new turn when the thread is idle."
        )
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var explanation: String {
    let draft = editor.draft
    if draft.threadMode == "new_thread" { return "Each run starts a new thread with the workspace and model below." }
    let fresh = draft.threadMode == "fresh_session"
    let text =
      draft.threadId.isEmpty
      ? fresh
        ? "The first run starts a thread with the workspace and model below. Later runs post there, each in a fresh session without earlier runs’ context."
        : "The first run starts a thread with the workspace and model below. Later runs continue that conversation."
      : fresh
        ? "Each run starts a fresh session in this thread, without earlier runs’ context."
        : "Each run continues this conversation, in its workspace and with its current model."
    return "\(text) Deleting the thread also deletes this task."
  }
}

private struct WorkspaceSection: View {
  @Environment(AppModel.self) private var model
  @Bindable var editor: EditorModel
  let server: Server

  var body: some View {
    let draft = editor.draft
    SwiftUI.Section {
      Picker("Project", selection: Binding(get: { draft.projectId }, set: { editor.draft.move(to: $0, saved: editor.task) })) {
        if server.project(draft.projectId) == nil { Text("Select a project").tag(draft.projectId) }
        ForEach(model.projects.filter { $0.serverId == server.id }) { Text($0.title).tag($0.id) }
      }
      Picker("Workspace", selection: $editor.draft.workspaceMode) {
        Text("Create a new worktree").tag("worktree")
        Text("Use the project checkout").tag("root")
        Text("Use a specific checkout").tag("existing_worktree")
      }
      if draft.workspaceMode == "worktree" {
        LabeledContent("Base branch") {
          HStack(spacing: 6) {
            TextField("Base branch", text: $editor.draft.baseRef, prompt: Text(TaskDraft.baseRef("", refs: editor.refs)))
              .labelsHidden().autocorrectionDisabled().multilineTextAlignment(.trailing)
            if !editor.localBranches.isEmpty {
              Menu("Branches", systemImage: "arrow.triangle.branch") {
                ForEach(editor.localBranches.prefix(40), id: \.self) { branch in Button(branch) { editor.draft.baseRef = branch } }
              }
              .labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize().help("Pick a branch")
            }
          }
        }
        Toggle("Start from origin", isOn: $editor.draft.startFromOrigin)
      } else if draft.workspaceMode == "existing_worktree" {
        TextField("Checkout path", text: $editor.draft.existingWorktreePath, prompt: Text("/path/to/checkout")).autocorrectionDisabled()
      }
    }
    .task(id: "\(server.id) \(draft.projectId)") { await editor.loadBranches(on: server) }
  }
}

private struct ModelRows: View {
  @Bindable var editor: EditorModel
  let server: Server

  var body: some View {
    let bound = editor.draft.threadMode != "new_thread" && !editor.draft.threadId.isEmpty
    // Bound runs use the thread's own model, so that is what is shown.
    let choice = bound ? server.shell.threads[editor.draft.threadId]?.model : editor.effectiveModel(on: server)
    let agent = server.agent(choice?.agentId)
    let chosen = agent?.models.first { $0.id == choice?.model }
    LabeledContent("Model") {
      Menu(chosen?.name ?? choice?.model ?? "No model available") {
        ForEach(server.agents.filter { $0.isReady && !$0.models.isEmpty }) { agent in
          SwiftUI.Section(agent.name) {
            ForEach(agent.models) { entry in
              Toggle(entry.name, isOn: Binding(
                get: { choice?.agentId == agent.id && choice?.model == entry.id },
                set: { _ in editor.draft.model = ModelChoice(agentId: agent.id, model: entry.id) }))
            }
          }
        }
      }
      .fixedSize().disabled(bound)
    }
    if !bound, let choice, let chosen {
      ForEach(chosen.options) { option in
        if option.choices.isEmpty {
          Toggle(option.label, isOn: Binding(
            get: { choice.options[option.id]?.bool ?? false }, set: { set(option.id, .bool($0), on: choice) }))
        } else {
          Picker(option.label, selection: Binding(
            get: { choice.options[option.id]?.string ?? option.choices.first(where: \.isDefault)?.id ?? option.choices.first?.id ?? "" },
            set: { set(option.id, .string($0), on: choice) })
          ) {
            ForEach(option.choices) { Text($0.label).tag($0.id) }
          }
        }
      }
    }
  }

  private func set(_ option: String, _ value: JSON, on choice: ModelChoice) {
    var next = choice
    next.options[option] = value
    editor.draft.model = next
  }
}

private struct ScheduleSection: View {
  @Environment(AppModel.self) private var model
  @Bindable var editor: EditorModel
  let server: Server
  let feed: Feed
  let saved: ScheduledTask?

  private var kinds: [ScheduleKind] {
    ScheduleKind.allCases.filter { $0 != .once || feed.abilities.once || editor.draft.kind == .once }
  }

  var body: some View {
    let draft = editor.draft
    SwiftUI.Section("Schedule") {
      if case .interval(let every)? = editor.task?.schedule, every < 60_000 {
        Text("This task uses a legacy interval below one minute. Saving updates it to at least one minute.")
          .font(.callout).foregroundStyle(.secondary)
      }
      Picker("Schedule", selection: Binding(get: { draft.kind }, set: pick)) {
        ForEach(kinds, id: \.self) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented).labelsHidden()
      switch draft.kind {
      case .fixed: fixed
      case .once:
        DatePicker("Run on", selection: Binding(
          get: { LocalTime.date(draft.runAt) ?? .now }, set: { editor.draft.runAt = LocalTime.text($0) }),
          displayedComponents: [.date, .hourAndMinute])
      case .interval:
        LabeledContent("Run every") {
          HStack(spacing: 6) {
            TextField("Minutes", text: $editor.draft.intervalMinutes).labelsHidden().frame(width: 60).multilineTextAlignment(.trailing)
            Text(draft.intervalMinutes == "1" ? "minute" : "minutes")
          }
        }
      case .webhook: WebhookRows(editor: editor, server: server, saved: saved)
      }
    }
    if draft.kind == .webhook { FilterSection(editor: editor) }
  }

  private var fixed: some View {
    // A time of day has no date or zone, so the field works on a day where clocks never move.
    let time = Binding(
      get: { LocalTime.date("2026-01-01T\(editor.draft.timeOfDay)", in: .gmt) ?? .now },
      set: { editor.draft.timeOfDay = String(LocalTime.text($0, in: .gmt).suffix(5)) })
    return Group {
      DatePicker(
        ["Run at", ScheduleWords.zoneLabel(feed.timeZone).map { "(\($0))" }].compactMap(\.self).joined(separator: " "),
        selection: time, displayedComponents: .hourAndMinute
      )
      .environment(\.timeZone, .gmt)
      LabeledContent("On") {
        HStack(spacing: 4) {
          ForEach(ScheduleWords.weekdayOrder, id: \.self) { day in
            Toggle(String(ScheduleWords.weekdayNames[day].prefix(2)), isOn: Binding(
              get: { editor.draft.weekdays.contains(day) },
              set: { on in
                if on {
                  editor.draft.weekdays.insert(day)
                } else if editor.draft.weekdays.count > 1 {
                  editor.draft.weekdays.remove(day)
                }
              }))
            .toggleStyle(.button)
            .accessibilityLabel(ScheduleWords.weekdayNames[day])
          }
        }
      }
    }
  }

  private func pick(_ kind: ScheduleKind) {
    editor.draft.kind = kind
    if kind == .once, editor.draft.runAt.isEmpty { editor.draft.runAt = LocalTime.text(LocalTime.nextHour(after: .now)) }
    if kind == .webhook, editor.draft.prompt.allSatisfy(\.isWhitespace) { editor.draft.prompt = TaskDraft.webhookPrompt }
  }
}

private struct WebhookRows: View {
  @Environment(AppModel.self) private var model
  @Bindable var editor: EditorModel
  let server: Server
  let saved: ScheduledTask?
  @State private var confirmsRotate = false
  @State private var copied = false

  var body: some View {
    if let saved, let path = saved.webhookPath {
      let address = WebhookAddress(path: path, url: saved.webhookURL, server: server.session.server.base)
      VStack(alignment: .leading, spacing: 6) {
        Text("URL")
        // Shown and copied only. Whoever has it can run the prompt.
        Text(address.address).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        HStack {
          Button(copied ? "Copied" : "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(address.address, forType: .string)
            copied = true
          }
          Button("Rotate…") { confirmsRotate = true }.disabled(server.status != .online)
        }
      }
      .confirmationDialog("Rotate this webhook URL?", isPresented: $confirmsRotate, titleVisibility: .visible) {
        Button("Rotate", role: .destructive) {
          copied = false
          Task { await Automations.shared.rotateWebhook(saved, on: server, model: model) }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The current URL stops working.")
      }
      if let note = address.note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    } else {
      Text("The URL appears after you save.").foregroundStyle(.secondary)
    }
    Text(
      "Each request runs the prompt. Use {{body.path}}, {{headers.name}}, {{query.name}}, {{body}} or {{request}} in the prompt; only what it names reaches the agent."
    )
    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    TextField("Skip requests older than", text: $editor.draft.maxDeliveryAgeMinutes, prompt: Text("Run every request"))
    Text("Minutes, optional.").font(.caption).foregroundStyle(.secondary)
    TextField("Duplicate request key", text: $editor.draft.replayKey, prompt: Text("{{headers.x-delivery-id}}")).autocorrectionDisabled()
    Text("Requests with the same key run only once within 7 days.").font(.caption).foregroundStyle(.secondary)
    TextField("Coalesce key", text: $editor.draft.coalesceKey, prompt: Text("{{body.id}}")).autocorrectionDisabled()
    TextField("Coalesce window", text: $editor.draft.coalesceWindowSeconds, prompt: Text("120"))
    Text("Seconds, 10 to 3600. Coalescing runs the latest payload once when the window from the first delivery closes. Empty keys run normally.")
      .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    Toggle("Require signature", isOn: $editor.draft.signatureEnabled)
    if editor.draft.signatureEnabled {
      Text("Reject requests without a valid HMAC-SHA256 signature of the body.").font(.caption).foregroundStyle(.secondary)
      TextField("Header", text: $editor.draft.signatureHeader).autocorrectionDisabled()
      TextField("Prefix", text: $editor.draft.signaturePrefix).autocorrectionDisabled()
      Picker("Encoding", selection: $editor.draft.signatureEncoding) {
        Text("hex").tag("hex")
        Text("base64").tag("base64")
      }
      SecureField("Secret", text: $editor.draft.signatureSecret, prompt: Text(saved?.webhookHasSecret == true ? "Unchanged" : "Shared secret"))
    }
  }
}

private struct FilterSection: View {
  @Bindable var editor: EditorModel

  var body: some View {
    SwiftUI.Section {
      ForEach($editor.draft.filters) { $filter in
        HStack(spacing: 6) {
          TextField("Path", text: $filter.path, prompt: Text("headers.x-github-event")).labelsHidden().autocorrectionDisabled()
            .accessibilityLabel("Filter path")
          Picker("Operator", selection: $filter.op) {
            ForEach(FilterDraft.ops, id: \.0) { Text($0.1).tag($0.0) }
            if !FilterDraft.ops.contains(where: { $0.0 == filter.op }) { Text(filter.op).tag(filter.op) }
          }
          .labelsHidden().fixedSize()
          if filter.op != "exists" {
            TextField("Value", text: $filter.value, prompt: Text(filter.op == "in" ? "opened, reopened" : "value"))
              .labelsHidden().autocorrectionDisabled().accessibilityLabel("Filter value")
          }
          Button("Remove Filter", systemImage: "minus.circle") { editor.draft.filters.removeAll { $0.id == filter.id } }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
      }
      Button("Add Filter", systemImage: "plus") { editor.draft.filters.append(FilterDraft()) }
        .disabled(editor.draft.filters.count >= 16)
    } header: {
      Text("Filters")
      Text("Run only when every filter matches. Other requests are logged as filtered. Separate “is one of” values with commas; a value can’t contain a comma.")
        .font(.callout).foregroundStyle(.secondary)
    }
  }
}
