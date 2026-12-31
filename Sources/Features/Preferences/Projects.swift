import AppKit
import O2Core
import SwiftUI
import T3Kit

/// Each project: what it is called and looks like, and where it differs from its machine.
struct ProjectsPane: View {
  @State private var data = ProjectData()

  var body: some View {
    Pane(reach: .one) { servers in
      if let server = servers.first { ProjectList(server: server, data: data) }
    }
  }
}

private struct ProjectList: View {
  let server: Server
  let data: ProjectData

  private var store: Store { .shared }

  var body: some View {
    let projects = server.shell.projects.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    let chosen = projects.first { $0.id == store.project } ?? projects.first { !$0.isArchived } ?? projects.first
    Page {
      if let chosen {
        Section {
          Picker("Project", selection: Binding(get: { chosen.id }, set: { store.project = $0 })) {
            ForEach(projects) { Text($0.isArchived ? "\($0.title) (archived)" : $0.title).tag($0.id) }
          }
          .id("project-overview")
        }
        ProjectForm(server: server, project: chosen, data: data).id(chosen.id)
      } else {
        Text("This machine has no projects yet.").foregroundStyle(.secondary)
      }
    }
    .task(id: server.connection.map(ObjectIdentifier.init)) { await data.follow(server) }
  }
}

private struct ProjectForm: View {
  @Environment(AppModel.self) private var model
  let server: Server
  let project: Project
  let data: ProjectData
  @State private var layout = LayoutCommands()

  private var store: Store { .shared }
  private var raw: JSON { data.projects[project.id] ?? [:] }
  private var targets: [Target] { [Target(server: server, project: project.id)] }
  private var isOnline: Bool { server.status == .online }

  var body: some View {
    Section("Overview") {
      LabeledContent {
        DraftField(title: "Name", value: project.title) { name in
          let name = name.trimmingCharacters(in: .whitespaces)
          if name.isEmpty { store.failure = "Project title cannot be empty." } else { change(["title": .string(name)]) }
        }
        .frame(width: 220)
      } label: {
        Text("Name")
        Text("The name in the sidebar and thread lists.")
      }
      .disabled(!isOnline)
      .task(id: server.connection.map(ObjectIdentifier.init)) { await layout.load(server, project.id) }
      IconRow(project: project, picture: model.picture(of: project), raw: raw, change: change).disabled(!isOnline)
      if store.supports("projectOrganization", server) {
        Toggle(isOn: Binding(get: { raw["pinnedAt"]?.string != nil }, set: { change(["pinned": .bool($0)]) })) {
          Text("Pin")
          Text("Pinned projects come first in project pickers.")
        }
        .disabled(!isOnline)
        LabeledContent {
          Button(project.isArchived ? "Unarchive" : "Archive") { change(["archived": .bool(!project.isArchived)]) }
        } label: {
          Text("Archive")
          Text(
            project.isArchived
              ? "Hidden from project pickers. Threads and files are kept."
              : "Hides the project from project pickers. Threads and files are kept.")
        }
        .disabled(!isOnline)
      }
      folderRow
    }
    ActionsSection(server: server, project: project, raw: raw)
    if raw["trackedFolders"] != nil {
      FoldersSection(folders: raw["trackedFolders"]?.array ?? [], change: change).disabled(!isOnline)
    }
    LayoutSection(server: server, project: project, layout: layout)
    if store.supports("projectSettingsOverrides", server) {
      overrides
    } else {
      Section { Text("Update T3 Code on \(server.name) to give projects their own settings.").foregroundStyle(.secondary) }
    }
    RemoveSection(server: server, project: project).disabled(!isOnline)
  }

  @ViewBuilder private var overrides: some View {
    Section {
      NewThreadRows(targets: targets)
    } header: {
      Text("New Threads")
    } footer: {
      Text("These follow \(server.name) until they are changed here.")
    }
    Section("Worktrees and Branches") {
      WorktreeRows(targets: targets)
      BranchRows(targets: targets)
    }
    if store.supports("projectWorktreeCleanup", server) { CleanupSection(targets: targets) }
    Section("Source Control") {
      AutoPull(targets: targets)
      WritingRows(targets: targets)
      ModelSetting(
        path: "sourceControlWriterModelSelection", title: "Source control writer model", none: "Text generation model", targets: targets)
      MergeRows(targets: targets)
      ModelSetting(path: "reviewGuideModelSelection", title: "Review guide model", none: "Writer model", targets: targets)
      Paragraph(path: "reviewGuideInstructions", title: "Review guide instructions", targets: targets)
    }
    Section("Threads") {
      SettleRules(targets: targets)
      ModelSetting(path: "textGenerationModelSelection", title: "Text generation model", targets: targets)
      Paragraph(path: "threadTitleInstructions", title: "Thread title instructions", targets: targets)
      Choice(
        path: "responseStreamingMode", title: "Response streaming", targets: targets,
        options: [("Show finished paragraphs", "paragraph"), ("Wait for the full response", "turn")])
      Flag(path: "continueThreadsAfterServerUpdate", title: "Continue threads after restarts", targets: targets)
      AgentToolRows(targets: targets)
    }
  }

  private var folderRow: some View {
    LabeledContent {
      Button("Copy Path") {
        Outside.copy(project.path)
      }
      if server.isThisMac {
        Button("Show in Finder") { Outside.reveal(project.path) }
      }
    } label: {
      Text("Folder")
      Text(project.path).textSelection(.enabled)
    }
  }

  private func change(_ fields: [String: JSON]) {
    Task { _ = await store.call(server, "projects.mutate", ProjectChange.update(project.id, fields)) }
  }
}

// MARK: - Icon

private struct IconRow: View {
  let project: Project
  let picture: ProjectPicture
  let raw: JSON
  let change: ([String: JSON]) -> Void
  /// Set while an image file is being named, before there is one to save.
  @State private var namesFile = false

  private static let symbols = [
    "folder", "code", "terminal", "globe", "database", "server", "box", "book-open", "rocket", "flask-conical", "wrench", "hammer",
    "bug", "palette", "smartphone", "shield", "bot", "zap", "star", "heart", "music", "camera", "shopping-cart", "cloud", "cpu",
  ]

  private var icon: JSON? { raw["projectIcon"].flatMap { $0.isNull ? nil : $0 } }
  private var file: String? { raw["faviconPath"]?.string }
  private var kind: String { namesFile ? "file" : icon?["kind"]?.string ?? (file == nil ? "automatic" : "file") }
  private var color: String { icon?["color"]?.string ?? "blue" }

  var body: some View {
    LabeledContent {
      ProjectBadge(picture: picture)
      Picker("Project icon", selection: Binding(get: { kind }, set: choose)) {
        Text("Automatic").tag("automatic")
        Text("Letters").tag("monogram")
        Text("Symbol").tag("lucide")
        Text("Emoji").tag("emoji")
        Text("Image File").tag("file")
      }
      .labelsHidden().fixedSize()
    } label: {
      Text("Project icon")
    }
    switch kind {
    case "monogram":
      HStack {
        DraftField(title: "Letters", value: icon?["text"]?.string ?? "") { save(["kind": "monogram", "text": .string($0), "color": .string(color)]) }
          .frame(width: 80)
        colors
      }
    case "lucide":
      HStack {
        let name = icon?["name"]?.string ?? "folder"
        Picker("Symbol", selection: Binding(get: { name }, set: { save(["kind": "lucide", "name": .string($0), "color": .string(color)]) })) {
          ForEach(Self.symbols.contains(name) ? Self.symbols : [name] + Self.symbols, id: \.self) { Text($0).tag($0) }
        }
        .fixedSize()
        colors
      }
    case "emoji":
      LabeledContent("Emoji") {
        DraftField(title: "Emoji", value: icon?["emoji"]?.string ?? "") { save(["kind": "emoji", "emoji": .string($0)]) }.frame(width: 80)
      }
    case "file":
      LabeledContent {
        DraftField(title: "Image file", value: file ?? "", prompt: "public/icon.png") { path in
          if !path.isEmpty { change(["faviconPath": .string(path), "projectIcon": .null]) }
        }
        .frame(width: 220)
      } label: {
        Text("Image file")
        Text("Its path in the project.")
      }
    default: EmptyView()
    }
  }

  private var colors: some View {
    Picker("Color", selection: Binding(get: { color }, set: { new in icon.map { save($0.setting("color", .string(new))) } })) {
      ForEach(ProjectIcon.Tint.allCases, id: \.rawValue) { Text($0.rawValue.capitalized).tag($0.rawValue) }
    }
    .fixedSize()
  }

  private func save(_ icon: JSON) { change(["projectIcon": icon, "faviconPath": .null]) }

  private func choose(_ kind: String) {
    namesFile = kind == "file"
    let letters = String(project.title.first ?? "P").uppercased()
    switch kind {
    case "monogram": save(["kind": "monogram", "text": .string(letters), "color": "blue"])
    case "lucide": save(["kind": "lucide", "name": "folder", "color": "blue"])
    case "emoji": save(["kind": "emoji", "emoji": "📁"])
    case "automatic": change(["projectIcon": .null, "faviconPath": .null])
    default: break
    }
  }
}

// MARK: - Worktree cleanup

/// A project can clean its worktrees by its machine's rules, by none, or by its own.
private struct CleanupSection: View {
  let targets: [Target]

  private var store: Store { .shared }

  var body: some View {
    let target = targets[0]
    let project = target.project ?? ""
    let settings = store.settings(of: target.server)
    let own = Rules.override("worktreeCleanup", in: settings, project: project)
    let mode = own?["mode"]?.string ?? "inherit"
    Section("Worktree Cleanup") {
      Picker(selection: Binding(get: { mode }, set: choose)) {
        Text("Same as Machine").tag("inherit")
        Text("Off").tag("off")
        Text("Custom").tag("custom")
      } label: {
        Text("Automatic worktree cleanup")
        Text("Branches and thread history are kept.")
      }
      .id("worktreeCleanup")
      if mode == "custom" {
        CleanupRules(rules: Rules.cleanup(settings, project: project), isSettledSupported: store.supports("settledWorktreeCleanup", target.server)) {
          name, value in
          save { Rules.patch("worktreeCleanup", to: ["mode": "custom", "rules": Rules.cleanup($0, project: project).setting(name, value)], in: $0, project: project) }
        }
      }
    }
    .disabled(target.server.status != .online)
  }

  private func choose(_ mode: String) {
    let project = targets[0].project ?? ""
    save { settings in
      switch mode {
      case "off": Rules.patch("worktreeCleanup", to: ["mode": "off"], in: settings, project: project)
      case "custom":
        Rules.patch("worktreeCleanup", to: ["mode": "custom", "rules": Rules.cleanup(settings, project: project)], in: settings, project: project)
      default: Rules.reset("worktreeCleanup", in: settings, project: project)
      }
    }
  }

  private func save(_ patch: @escaping (JSON) -> JSON) {
    store.save(to: targets.map(\.server)) { _, settings in patch(settings) }
  }
}

private struct CleanupRules: View {
  let rules: JSON
  let isSettledSupported: Bool
  let save: (String, JSON) -> Void

  var body: some View {
    flag("worktreeOnDelete", "Delete worktrees with deleted threads")
    flag("worktreeOnMerge", "Delete merged worktrees")
    days("worktreeAfterDays", "Delete inactive worktrees", from: 1)
    if isSettledSupported { days("worktreeSettledAfterDays", "Delete settled worktrees", from: 0) }
    flag("worktreeUnchanged", "Delete unchanged worktrees")
    Picker("Keep worktrees with local changes", selection: Binding(
      get: { rules["worktreeKeepWhen"]?.string ?? "uncommitted-changes" }, set: { save("worktreeKeepWhen", .string($0)) })
    ) {
      Text("Any local files").tag("any-local-files")
      Text("Uncommitted changes").tag("uncommitted-changes")
      Text("Edited tracked files").tag("tracked-changes")
    }
  }

  private func flag(_ name: String, _ title: String) -> some View {
    Toggle(title, isOn: Binding(get: { rules[name]?.bool == true }, set: { save(name, .bool($0)) }))
  }

  @ViewBuilder private func days(_ name: String, _ title: String, from lowest: Int) -> some View {
    let value = rules[name]?.int
    LabeledContent(title) {
      if let value {
        DraftField(title: "\(title), days", value: String(value)) { text in
          if let number = Int(text) { save(name, .number(Double(min(max(number, lowest), 3650)))) }
        }
        .frame(width: 56)
        Text("days")
      }
      Toggle(title, isOn: Binding(get: { value != nil }, set: { save(name, $0 ? 8 : .null) })).labelsHidden()
    }
  }
}

// MARK: - Removing

private struct RemoveSection: View {
  let server: Server
  let project: Project
  @State private var threads: [String]?

  private var store: Store { .shared }

  var body: some View {
    Section("Danger") {
      LabeledContent {
        Button("Remove Project…", role: .destructive) { Task { await count() } }
      } label: {
        Text("Remove project")
        Text("Deletes the project entry and its threads. Files on disk are not touched.")
      }
      .confirmationDialog(
        "Remove \(project.title)?", isPresented: Binding(get: { threads != nil }, set: { if !$0 { threads = nil } }), presenting: threads
      ) { threads in
        Button("Remove Project", role: .destructive) {
          Task { _ = await store.call(server, "projects.mutate", ProjectChange.delete(project.id, threads: threads)) }
        }
      } message: { threads in
        Text("Its \(threads.count) thread\(threads.count == 1 ? "" : "s") and their history are deleted. Files on disk are not touched.")
      }
    }
  }

  /// Archived threads are not in the thread list, and go with the project too.
  private func count() async {
    guard let archived = await store.call(server, "orchestration.getArchivedShellSnapshot") else { return }
    let shelved = (archived["threads"]?.array ?? []).filter { $0["projectId"]?.string == project.id }.compactMap { $0["id"]?.string }
    threads = server.shell.threads.values.filter { $0.projectId == project.id }.map(\.id) + shelved
  }
}
