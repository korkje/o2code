import O2Core
import SwiftUI
import T3Kit

// MARK: - Actions

/// T3's rules for a project's actions (projectScripts.ts).
enum Actions {
  static let icons = ["play", "test", "lint", "configure", "build", "debug"]

  /// Which list a project uses. `raw` is what older servers keep on the project itself.
  static func list(in settings: JSON, project: String, raw: JSON) -> [JSON] {
    if let own = Rules.override("defaultProjectScripts", in: settings, project: project)?.array { return own }
    let shared = settings["defaultProjectScripts"]?.array ?? []
    if settings["projectSettingsFolded"]?.bool == true { return shared }
    let legacy = settings["projectScriptOverrides"]?[project]
    if legacy?.isNull == true { return shared }
    if let legacy = legacy?.array { return legacy }
    let own = raw["scripts"]?.array ?? []
    return own.isEmpty ? shared : own
  }

  /// T3 keys shortcuts by this id, and its command names allow no longer ones.
  static func nextId(_ name: String, taken: Set<String>) -> String {
    var base = name.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-")
    base = String(base.prefix(24)).trimmingCharacters(in: ["-"])
    if base.isEmpty { base = "script" }
    var id = base
    var number = 2
    while taken.contains(id) {
      let suffix = "-\(number)"
      id = base.prefix(24 - suffix.count) + suffix
      number += 1
    }
    return id
  }

  /// The list with this one added or replaced. Only one sets a worktree up and only one runs on settle.
  static func saving(_ action: JSON, into list: [JSON]) -> [JSON] {
    var next = list.map { other in
      guard other["id"] != action["id"] else { return action }
      var other = other
      for role in ["runOnWorktreeCreate", "runOnSettle"] where action[role]?.bool == true && other[role]?.bool == true {
        other = other.setting(role, false)
      }
      return other
    }
    if !next.contains(where: { $0["id"] == action["id"] }) { next.append(action) }
    return next
  }
}

struct ActionsSection: View {
  let server: Server
  let project: Project
  let raw: JSON
  @State private var name = ""
  @State private var command = ""

  private var store: Store { .shared }

  var body: some View {
    let settings = store.settings(of: server)
    let actions = Actions.list(in: settings, project: project.id, raw: raw)
    Section {
      ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
        ActionRow(action: action, save: { save(Actions.saving($0, into: actions)) }) {
          save(actions.filter { $0["id"] != action["id"] })
        }
      }
      HStack {
        TextField("Name", text: $name, prompt: Text("Name")).labelsHidden().frame(width: 140)
        TextField("Command", text: $command, prompt: Text("Command")).labelsHidden().onSubmit { add(to: actions) }
        Button("Add Action") { add(to: actions) }
          .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || command.trimmingCharacters(in: .whitespaces).isEmpty)
      }
      .textFieldStyle(.roundedBorder)
    } header: {
      HStack {
        Text("Actions")
        Spacer()
        if Rules.override("defaultProjectScripts", in: settings, project: project.id) != nil {
          Button("Use the Machine’s Actions") {
            store.save(to: [server]) { Rules.reset("defaultProjectScripts", in: $1, project: project.id) }
          }
          .buttonStyle(.link)
        }
      }
    }
    .disabled(server.status != .online)
    .id("defaultProjectScripts")
  }

  private func add(to actions: [JSON]) {
    let (name, command) = (name.trimmingCharacters(in: .whitespaces), command.trimmingCharacters(in: .whitespaces))
    guard !name.isEmpty, !command.isEmpty else { return }
    let settings = store.settings(of: server)
    let lists = [settings["defaultProjectScripts"]?.array ?? [], actions]
      + (settings["projectSettingsOverrides"]?.object ?? [:]).values.map { $0["defaultProjectScripts"]?.array ?? [] }
    let taken = Set(lists.joined().compactMap { $0["id"]?.string })
    let action: JSON = [
      "id": .string(Actions.nextId(name, taken: taken)), "name": .string(name), "command": .string(command), "icon": "play",
      "runOnWorktreeCreate": false,
    ]
    save(Actions.saving(action, into: actions))
    (self.name, self.command) = ("", "")
  }

  private func save(_ actions: [JSON]) {
    store.save(to: [server]) { Rules.patch("defaultProjectScripts", to: .array(actions), in: $1, project: project.id) }
  }
}

private struct ActionRow: View {
  let action: JSON
  let save: (JSON) -> Void
  let delete: () -> Void
  @State private var isOpen = false
  @State private var asks = false

  private var name: String { action["name"]?.string ?? "Action" }

  var body: some View {
    DisclosureGroup(isExpanded: $isOpen) {
      LabeledContent("Name") {
        DraftField(title: "Name", value: name) { if !$0.isEmpty { save(action.setting("name", .string($0))) } }.frame(width: 220)
      }
      LabeledContent("Command") {
        DraftField(title: "Command", value: action["command"]?.string ?? "") {
          if !$0.isEmpty { save(action.setting("command", .string($0))) }
        }
        .frame(width: 320)
      }
      Picker("Icon", selection: Binding(get: { action["icon"]?.string ?? "play" }, set: { save(action.setting("icon", .string($0))) })) {
        ForEach(Actions.icons, id: \.self) { Text($0.capitalized).tag($0) }
      }
      flag("runOnWorktreeCreate", "Run automatically when a worktree is created")
      flag("runOnSettle", "Run when a thread settles")
      flag("stopOnSettle", "Stop when a thread settles")
      Button("Delete Action…", role: .destructive) { asks = true }
        .confirmationDialog("Delete \(name)?", isPresented: $asks) { Button("Delete Action", role: .destructive, action: delete) }
    } label: {
      LabeledContent(name) { Text(action["command"]?.string ?? "").font(.body.monospaced()).lineLimit(1).truncationMode(.middle) }
    }
  }

  private func flag(_ key: String, _ title: String) -> some View {
    Toggle(title, isOn: Binding(get: { action[key]?.bool == true }, set: { save(action.setting(key, .bool($0))) }))
  }
}

// MARK: - Folders

/// Folders the project works in besides its own.
struct FoldersSection: View {
  let folders: [JSON]
  let change: ([String: JSON]) -> Void
  @State private var path = ""

  var body: some View {
    Section {
      ForEach(folders.compactMap { $0["path"]?.string }, id: \.self) { path in
        let folder = folders.first { $0["path"]?.string == path }
        LabeledContent {
          if folder?["discovered"]?.bool == true {
            Text("Found in the project").foregroundStyle(.secondary)
          } else {
            Button("Remove") { change(["untrackFolders": [.string(path)]]) }
          }
        } label: {
          Text(folder?["name"]?.string ?? path)
          Text(path)
        }
      }
      HStack {
        TextField("Folder", text: $path, prompt: Text("/path/to/repository")).labelsHidden().textFieldStyle(.roundedBorder).onSubmit(add)
        Button("Add Folder", action: add).disabled(!path.hasPrefix("/"))
      }
    } header: {
      Text("Repositories")
    }
    .id("trackedFolders")
  }

  private func add() {
    let trimmed = path.trimmingCharacters(in: .whitespaces)
    let clean = trimmed.count > 1 && trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
    guard clean.hasPrefix("/"), clean != "/" else { return }
    let name = String(clean.split(separator: "/").last?.prefix(128) ?? "")
    change(["trackFolders": [["path": .string(clean), "name": .string(name)]]])
    path = ""
  }
}

// MARK: - Worktree layout

/// Commands from the project's t3.json, which run only as approved here.
@Observable final class LayoutCommands {
  private(set) var commands: [JSON] = []
  private(set) var failure: String?

  func load(_ server: Server, _ project: String) async {
    guard server.status == .online, let connection = server.connection else { return }
    do {
      let result = try await connection.call("workspace.layoutCommands", ["projectId": .string(project)], limit: .seconds(30))
      (commands, failure) = (result["commands"]?.array ?? [], nil)
    } catch {
      let reason = Failures.describe(error)
      // An older server has no such call, and then no commands to show.
      failure = reason.contains("Unknown request") ? nil : reason
    }
  }

  /// Approving sends the text on screen, so a file that changed since is not approved unseen.
  func approve(_ kind: String, _ command: String?, _ server: Server, _ project: String) async {
    let approval: JSON = ["kind": .string(kind), "command": JSON(command)]
    let payload: JSON = ["projectId": .string(project), "approvals": [approval]]
    _ = await Store.shared.call(server, "workspace.approveLayoutCommands", payload)
    await load(server, project)
  }
}

struct LayoutSection: View {
  let server: Server
  let project: Project
  let layout: LayoutCommands

  private var store: Store { .shared }

  var body: some View {
    let policy = store.configs[server.id]?["managedPolicy"]
    let isOff = policy?["limits"]?["worktreeLayoutCommands"]?.bool == false
    if let failure = layout.failure {
      Section("Worktree Layout") {
        LabeledContent {
          Button("Retry") { Task { await layout.load(server, project.id) } }
        } label: {
          Text("Could not load the worktree layout commands")
          Text(failure)
        }
      }
    } else if !layout.commands.isEmpty {
      Section {
        ForEach(layout.commands.compactMap { $0["kind"]?.string }, id: \.self) { kind in
          let command = layout.commands.first { $0["kind"]?.string == kind }
          let text = command?["command"]?.string ?? ""
          let isApproved = command?["approved"]?.bool == true
          VStack(alignment: .leading) {
            LabeledContent {
              Button(isApproved ? "Revoke" : "Approve") { Task { await layout.approve(kind, isApproved ? nil : text, server, project.id) } }
                .disabled(server.status != .online || (!isApproved && isOff))
            } label: {
              Text("\(kind.capitalized) command")
              Text(isOff ? "Off" : isApproved ? "Approved" : "Needs approval")
            }
            Text(text).font(.body.monospaced()).textSelection(.enabled)
          }
        }
      } header: {
        Text("Worktree Layout")
      } footer: {
        Text(
          isOff
            ? "\(policy?["organization"]?.string ?? "An administrator")’s policy does not allow project worktree layout commands."
            : "This project’s t3.json sets up worktree threads with its own commands. They run on the machine with your permissions, and only as approved here.")
      }
      .id("worktreeLayout")
    }
  }
}
