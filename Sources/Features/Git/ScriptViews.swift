import O2Core
import SwiftUI
import T3Kit

/// The details card's row that runs the project's main script, with the others in its menu.
struct ScriptRow: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    let store = Scripts.shared
    if let context = store.context(model) {
      let scripts = store.scripts(context)
      let primary = store.primary(context)
      let importable = ProjectFile.importable(store.file[context.project.ref] ?? [], into: scripts)
      HStack(spacing: 0) {
        if let primary {
          Button { run(primary, context) } label: {
            Label("Run \(primary.name)", systemImage: primary.symbol).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          }
          .help(primary.command + (store.keys(primary.id, on: context.server.id).map { "  \($0.label)" } ?? ""))
          Menu {
            menu(context, scripts: scripts, importable: importable)
          } label: {
            Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.secondary).frame(width: 14, height: 16)
          }
          .menuIndicator(.hidden).fixedSize()
          .accessibilityLabel("Project scripts")
          .help("Project scripts")
        } else if !scripts.isEmpty || !importable.isEmpty {
          Menu {
            menu(context, scripts: scripts, importable: importable)
          } label: {
            Label("Scripts", systemImage: "play").frame(maxWidth: .infinity, alignment: .leading)
          }
        } else {
          Button { add(context) } label: {
            Label("Add Project Script…", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }
      .disabled(context.server.connection == nil)
      .task(id: context.project.ref) { await store.loadFile(context) }
    }
  }

  @ViewBuilder private func menu(_ context: ScriptContext, scripts: [Script], importable: [Script]) -> some View {
    let store = Scripts.shared
    ForEach(scripts) { script in
      Button { run(script, context) } label: {
        Label(script.menuName, systemImage: script.symbol)
        if let keys = store.keys(script.id, on: context.server.id) { Text(keys.label) }
      }
    }
    if !importable.isEmpty {
      Divider()
      Section("Import from t3.json") {
        ForEach(importable) { offered in
          Button { importScript(offered, context) } label: { Label(offered.name, systemImage: "square.and.arrow.down") }
        }
      }
    }
    Divider()
    if !scripts.isEmpty {
      Menu("Edit Script") {
        ForEach(scripts) { script in
          Button(script.menuName) {
            GitCenter.shared.sheet = .script(
              ScriptDraft(
                server: context.server.id, projectId: context.project.id, scriptId: script.id, script: script,
                keys: store.keys(script.id, on: context.server.id)))
          }
        }
      }
    }
    Button("Add Project Script…") { add(context) }
  }

  private func run(_ script: Script, _ context: ScriptContext) {
    Task { await Scripts.shared.run(script, context, model: model) }
  }

  private func add(_ context: ScriptContext) {
    GitCenter.shared.sheet = .script(
      ScriptDraft(server: context.server.id, projectId: context.project.id, script: Script(id: "", name: "", command: "")))
  }

  /// Copies it into the project; a failure opens the editor with what was tried.
  private func importScript(_ offered: Script, _ context: ScriptContext) {
    let draft = ScriptDraft(server: context.server.id, projectId: context.project.id, script: offered)
    Task {
      do { try await Scripts.shared.save(draft, model: model) } catch {
        model.problem = "Failed to import \(offered.name). \(Failures.describe(error))"
      }
    }
  }
}

/// Adds, changes or deletes a project script.
struct ScriptEditor: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var draft: ScriptDraft
  @State private var previewUrl: String
  @State private var problem: String?
  @State private var isSaving = false
  @State private var isDeleting = false
  @State private var isRecording = false
  @State private var monitor: Any?
  private let isEditing: Bool

  init(draft: ScriptDraft) {
    _draft = State(initialValue: draft)
    _previewUrl = State(initialValue: draft.script.previewUrl ?? "")
    isEditing = draft.scriptId != nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 3) {
        Text(isEditing ? "Edit Project Script" : "Add Project Script").font(.title3.weight(.semibold))
        Text("Scripts are commands of this project that run in the thread’s terminal.").foregroundStyle(.secondary)
      }
      .padding([.horizontal, .top], 20).padding(.bottom, 4)
      form
      Divider()
      HStack {
        if isEditing { Button("Delete…", role: .destructive) { isDeleting = true }.disabled(isSaving) }
        if let problem { Text(problem).foregroundStyle(.red).lineLimit(2).textSelection(.enabled) }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(isSaving ? "Saving…" : isEditing ? "Save Changes" : "Save Script") { save() }
          .keyboardShortcut(.defaultAction).disabled(isSaving)
      }
      .padding(16)
    }
    .frame(width: 500, height: 580)
    .onDisappear(perform: stopRecording)
    .alert("Delete script “\(draft.script.name)”?", isPresented: $isDeleting) {
      Button("Delete Script", role: .destructive, action: delete)
      Button("Cancel", role: .cancel) {}
    }
  }

  private var form: some View {
    Form {
      Section {
        TextField("Name", text: $draft.script.name, prompt: Text("Test"))
        Picker("Icon", selection: $draft.script.icon) {
          ForEach(Script.icons, id: \.id) { Label($0.label, systemImage: $0.symbol).tag($0.id) }
        }
        TextField("Command", text: $draft.script.command, prompt: Text("bun test"), axis: .vertical)
          .font(.body.monospaced()).lineLimit(2...6).autocorrectionDisabled()
        LabeledContent("Shortcut") {
          HStack {
            Button(isRecording ? "Press a shortcut…" : draft.keys?.label ?? "Record Shortcut") { isRecording ? stopRecording() : record() }
              .accessibilityLabel("Shortcut")
              .accessibilityValue(draft.keys?.label ?? "None")
            if draft.keys != nil {
              Button("Clear Shortcut", systemImage: "xmark.circle.fill") { draft.keys = nil }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
          }
        }
      } footer: {
        Text("Shortcuts apply to the whole server. Projects using the same script share its shortcut.")
      }
      Section {
        Toggle("Run automatically on worktree creation", isOn: $draft.script.runOnWorktreeCreate)
        Toggle("Wait for it to finish before the agent starts", isOn: $draft.script.waitsForSetup)
          .disabled(!draft.script.runOnWorktreeCreate)
        Toggle("Run in the thread’s worktree when the thread settles", isOn: $draft.script.runOnSettle)
        Toggle("Stop this script when the thread settles", isOn: $draft.script.stopOnSettle)
      }
      Section {
        TextField("Preview URL (optional)", text: $previewUrl, prompt: Text("http://localhost:5173")).autocorrectionDisabled()
        Toggle("Open the preview automatically when this script runs", isOn: $draft.script.opensPreview)
          .disabled(previewUrl.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }
    .formStyle(.grouped)
  }

  private func record() {
    isRecording = true
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      // Escape stops, Delete clears, and anything else with a modifier is taken.
      if event.keyCode == 53 {
        stopRecording()
      } else if event.keyCode == 51 && event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
        draft.keys = nil
        stopRecording()
      } else if let keys = Keys(event) {
        draft.keys = keys
        stopRecording()
      }
      return nil
    }
  }

  private func stopRecording() {
    monitor.map(NSEvent.removeMonitor)
    (monitor, isRecording) = (nil, false)
  }

  private func save() {
    var next = draft
    next.script.name = draft.script.name.trimmingCharacters(in: .whitespacesAndNewlines)
    next.script.command = draft.script.command.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !next.script.name.isEmpty else { return problem = "Name is required." }
    guard !next.script.command.isEmpty else { return problem = "Command is required." }
    let url = previewUrl.trimmingCharacters(in: .whitespaces)
    next.script.previewUrl = url.isEmpty ? nil : url
    if url.isEmpty { next.script.opensPreview = false }
    if !next.script.runOnWorktreeCreate { next.script.waitsForSetup = false }
    (isSaving, problem) = (true, nil)
    Task {
      do {
        try await Scripts.shared.save(next, model: model)
        dismiss()
      } catch {
        (isSaving, problem) = (false, Failures.describe(error))
      }
    }
  }

  private func delete() {
    guard let id = draft.scriptId, let server = model.server(draft.server) else { return }
    isSaving = true
    Task {
      do {
        try await Scripts.shared.delete(id, project: draft.projectId, server: server, model: model)
        dismiss()
      } catch {
        (isSaving, problem) = (false, Failures.describe(error))
      }
    }
  }
}
