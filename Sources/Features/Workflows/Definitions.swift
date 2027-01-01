import AppKit
import O2Core
import SwiftUI
import T3Kit

// The files that define a server's workflows, read and edited here as on T3's Definitions page.

struct DefinitionProblem: Equatable, Hashable {
  var message: String
  var file: String?
  var line: Int?

  var text: String { line.map { "Line \($0): \(message)" } ?? message }

  static func list(_ json: JSON?) -> [DefinitionProblem] {
    (json?.array ?? []).compactMap { problem in
      problem["message"]?.string.map { DefinitionProblem(message: $0, file: problem["file"]?.string, line: problem["line"]?.int) }
    }
  }
}

struct DefinitionFile: Equatable, Identifiable {
  var name: String
  var source: String
  var workflows: [String] = []
  var problems: [DefinitionProblem] = []

  var id: String { name }
}

struct DefinitionFiles: Equatable {
  var directory = ""
  /// The server was pointed at one file, so none can be added or taken away.
  var single = false
  var files: [DefinitionFile] = []
  /// What is wrong between files.
  var problems: [DefinitionProblem] = []

  init?(_ json: JSON) {
    guard let listed = json["files"]?.array else { return nil }
    directory = json["directory"]?.string ?? ""
    single = json["single"]?.bool ?? false
    files = listed.compactMap { file in
      guard let name = file["name"]?.string else { return nil }
      return DefinitionFile(
        name: name, source: file["source"]?.string ?? "", workflows: (file["workflows"]?.array ?? []).compactMap(\.string),
        problems: DefinitionProblem.list(file["problems"]))
    }
    problems = DefinitionProblem.list(json["problems"])
  }

  /// A new file is TypeScript unless its name says otherwise.
  static func fileName(_ wanted: String) -> String? {
    let name = wanted.trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { return nil }
    return name.contains(/\.(ts|mts|js|mjs)$/) ? name : "\(name).ts"
  }

  static let template = """
    const { workflow, step, agent, ask, stop } = T3;

    workflow(
      "my-workflow",
      { version: 1, payload: Schema.Struct({}) },
      Effect.fn(function* () {
        // yield* agent("first", { project: "/path/to/project", brief: "What to do." });
      }),
    );

    """
}

/// What is being written to one file. It is kept while other pages show, so nothing is lost by leaving.
struct DefinitionDraft: Equatable {
  /// The text on disk the draft started from.
  var baseline: String
  var text: String
  /// The file changed under the edits, and saving would replace that change.
  var isStale = false

  var isDirty: Bool { text != baseline }

  /// Takes a new reading of the file: an untouched editor follows it.
  mutating func read(_ source: String) {
    if source == text { (baseline, isStale) = (source, false) }
    else if !isDirty { (baseline, text, isStale) = (source, source, false) }
    else { isStale = source != baseline }
  }
}

@Observable final class Definitions {
  static let shared = Definitions()

  var files: [Server.ID: DefinitionFiles] = [:]
  var failure: [Server.ID: String] = [:]
  /// By server and file name.
  var drafts: [String: DefinitionDraft] = [:]
  var selected: [Server.ID: String] = [:]
  /// What the last save or delete of a file said.
  var answers: [String: (changed: Bool, problems: [DefinitionProblem])] = [:]
  var busy: Set<String> = []

  static func key(_ server: Server.ID, _ name: String) -> String { "\(server)/\(name)" }

  /// The files on disk, then the ones written here that are not saved yet.
  func names(_ server: Server.ID) -> [String] {
    let listed = files[server]?.files.map(\.name) ?? []
    let prefix = "\(server)/"
    return listed + drafts.keys.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
      .filter { !listed.contains($0) }.sorted()
  }

  func load(_ server: Server) async {
    guard server.status == .online, let connection = server.connection else { return }
    do {
      guard let read = DefinitionFiles(try await connection.call("workflows.getDefinition", [:], limit: .seconds(30))) else { return }
      files[server.id] = read
      failure[server.id] = nil
      for file in read.files {
        let key = Self.key(server.id, file.name)
        if drafts[key] == nil { drafts[key] = DefinitionDraft(baseline: file.source, text: file.source) }
        else { drafts[key]?.read(file.source) }
      }
    } catch is CancellationError {
    } catch ConnectionError.closed {
    } catch {
      failure[server.id] = error.localizedDescription
    }
  }

  func create(_ name: String, on server: Server.ID) {
    let key = Self.key(server, name)
    if !names(server).contains(name) { drafts[key] = DefinitionDraft(baseline: "", text: DefinitionFiles.template) }
    selected[server] = name
  }

  func save(_ name: String, on server: Server, model: AppModel) async {
    let key = Self.key(server.id, name)
    guard let draft = drafts[key], draft.isDirty, !busy.contains(key) else { return }
    busy.insert(key)
    defer { busy.remove(key) }
    let input: JSON = ["name": .string(name), "source": .string(draft.text)]
    guard let result = await Automations.shared.call("workflows.saveDefinition", input, on: server, model: model, failure: "Could not save \(name)")
    else { return }
    let changed = result["changed"]?.bool ?? false
    answers[key] = (changed, DefinitionProblem.list(result["problems"]))
    if changed {
      drafts[key]?.baseline = draft.text
      drafts[key]?.isStale = false
    }
    await load(server)
  }

  func delete(_ name: String, on server: Server, model: AppModel) async {
    let key = Self.key(server.id, name)
    if files[server.id]?.files.contains(where: { $0.name == name }) == true {
      guard
        let result = await Automations.shared.call(
          "workflows.deleteDefinition", ["name": .string(name)], on: server, model: model, failure: "Could not delete \(name)")
      else { return }
      let problems = DefinitionProblem.list(result["problems"])
      answers[key] = (result["changed"]?.bool ?? false, problems)
      guard result["changed"]?.bool == true else { return }
    }
    (drafts[key], selected[server.id]) = (nil, nil)
    await load(server)
  }
}

struct DefinitionsView: View {
  @Environment(AppModel.self) private var model
  let server: Server
  let feed: Feed
  @Bindable private var definitions = Definitions.shared
  @State private var isNaming = false
  @State private var newName = ""
  @State private var deleting: String?

  var body: some View {
    let names = definitions.names(server.id)
    let selected = definitions.selected[server.id].flatMap { names.contains($0) ? $0 : nil } ?? names.first
    Group {
      if let files = definitions.files[server.id] {
        HStack(spacing: 0) {
          list(files, names, selected: selected).frame(width: 220)
          Divider()
          if let selected {
            editor(selected, files)
          } else {
            ContentUnavailableView(
              "No Workflow Files", systemImage: "doc", description: Text("A file here defines workflows. It runs as soon as it is saved."))
          }
        }
      } else if let failure = definitions.failure[server.id] {
        ContentUnavailableView {
          Label("Could Not Read the Workflow Files", systemImage: "exclamationmark.triangle")
        } description: {
          Text(failure)
        } actions: {
          Button("Try Again") { Task { await definitions.load(server) } }
        }
      } else {
        ProgressView("Loading the workflow files…")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // Any change to the runs may be a changed file, such as one an agent wrote.
    .task(id: "\(server.id) \(feed.revision) \(server.status == .online)") { await definitions.load(server) }
    .confirmationDialog(
      "Delete \(deleting ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
      titleVisibility: .visible, presenting: deleting
    ) { name in
      Button("Delete", role: .destructive) { Task { await definitions.delete(name, on: server, model: model) } }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("The workflows it defines can no longer be started.")
    }
  }

  private func list(_ files: DefinitionFiles, _ names: [String], selected: String?) -> some View {
    VStack(spacing: 0) {
      List(names, id: \.self, selection: Binding(get: { selected }, set: { definitions.selected[server.id] = $0 })) { name in
        let file = files.files.first { $0.name == name }
        let isDirty = definitions.drafts[Definitions.key(server.id, name)]?.isDirty == true
        VStack(alignment: .leading, spacing: 2) {
          Text(name).lineLimit(1).truncationMode(.middle)
          Text(
            file.map { !$0.problems.isEmpty ? "Does not load" : $0.workflows.isEmpty ? "Defines no workflows" : $0.workflows.joined(separator: ", ") }
              ?? "Not saved yet"
          )
          .font(.caption).foregroundStyle(file?.problems.isEmpty == false ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)).lineLimit(1)
          if isDirty, file != nil { Text("Unsaved changes").font(.caption).foregroundStyle(.orange) }
        }
        .accessibilityElement(children: .combine)
      }
      .listStyle(.inset)
      if !files.single {
        Divider()
        Button("New File…", systemImage: "plus") {
          newName = ""
          isNaming = true
        }
        .buttonStyle(.borderless).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .popover(isPresented: $isNaming) {
          TextField("File name", text: $newName, prompt: Text("release.ts")).frame(width: 220).padding(12)
            .onSubmit {
              guard let name = DefinitionFiles.fileName(newName) else { return }
              definitions.create(name, on: server.id)
              isNaming = false
            }
        }
      }
    }
  }

  @ViewBuilder private func editor(_ name: String, _ files: DefinitionFiles) -> some View {
    let key = Definitions.key(server.id, name)
    let draft = definitions.drafts[key]
    let file = files.files.first { $0.name == name }
    let answer = definitions.answers[key]
    let isBusy = definitions.busy.contains(key)
    let isOnline = server.status == .online
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help("\(files.directory)/\(name)")
        Text(
          !isOnline ? "Not connected" : isBusy ? "Checking…" : draft?.isDirty == true ? "Unsaved changes"
            : answer?.changed == true && answer?.problems.isEmpty == true && file?.problems.isEmpty == true ? "Saved and running" : ""
        )
        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
        Spacer(minLength: 8)
        if !files.single { Button("Delete…") { deleting = name }.disabled(!isOnline || isBusy) }
        Button("Save") { Task { await definitions.save(name, on: server, model: model) } }
          .keyboardShortcut("s").disabled(!isOnline || isBusy || draft?.isDirty != true)
      }
      .padding(.horizontal, 12).padding(.vertical, 8)
      Divider()
      if draft?.isStale == true {
        HStack {
          Label("The file changed on disk while you were editing. Saving replaces that change.", systemImage: "exclamationmark.triangle")
            .font(.callout).fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("Load the File") {
            if let file { definitions.drafts[key] = DefinitionDraft(baseline: file.source, text: file.source) }
          }
          .help("Drops your changes")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        Divider()
      }
      if let answer, !answer.problems.isEmpty {
        ProblemList(
          title: answer.changed ? "Saved, but it does not run yet." : "Not saved. Nothing changed on the server.",
          problems: answer.problems)
      } else if let file, !file.problems.isEmpty {
        ProblemList(title: "The file on disk does not load. The last version that did keeps running.", problems: file.problems)
      } else if !files.problems.isEmpty {
        ProblemList(title: "These files do not fit together. What ran before keeps running.", problems: files.problems)
      }
      CodeEditor(text: Binding(get: { draft?.text ?? "" }, set: { definitions.drafts[key]?.text = $0 }))
        .id(key)
        .accessibilityLabel("Source of \(name)")
    }
  }
}

private struct ProblemList: View {
  let title: String
  let problems: [DefinitionProblem]

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).fontWeight(.medium).foregroundStyle(.red)
      ForEach(problems.prefix(6), id: \.self) { Text($0.text).foregroundStyle(.secondary).textSelection(.enabled) }
      if problems.count > 6 { Text("\(problems.count - 6) more").foregroundStyle(.secondary) }
    }
    .font(.callout).lineLimit(3)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 12).padding(.vertical, 8)
    Divider()
  }
}

/// A plain text view for code: none of the Mac's quote, dash or spelling changes, which break it.
private struct CodeEditor: NSViewRepresentable {
  @Binding var text: String

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    guard let view = scroll.documentView as? NSTextView else { return scroll }
    view.isRichText = false
    view.allowsUndo = true
    view.usesFindBar = true
    view.isIncrementalSearchingEnabled = true
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.isAutomaticSpellingCorrectionEnabled = false
    view.isContinuousSpellCheckingEnabled = false
    view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    view.textContainerInset = NSSize(width: 6, height: 8)
    view.string = text
    view.delegate = context.coordinator
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.text = $text
    if let view = scroll.documentView as? NSTextView, view.string != text { view.string = text }
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var text: Binding<String>
    init(text: Binding<String>) { self.text = text }

    func textDidChange(_ notification: Notification) {
      if let view = notification.object as? NSTextView { text.wrappedValue = view.string }
    }
  }
}
