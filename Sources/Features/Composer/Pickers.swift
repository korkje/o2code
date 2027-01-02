import O2Core
import SwiftUI
import T3Kit

extension Draft {
  func popover(_ names: String...) -> Binding<Bool> {
    Binding(get: { names.contains(self.popup ?? "") }, set: { if !$0 && names.contains(self.popup ?? "") { self.popup = nil } })
  }

  func chooseMachine(_ server: Server, scratch: Bool, model: AppModel) {
    if !files.isEmpty && server.id != model.server?.id {
      model.problem = "Remove attached files before switching machines."
      return
    }
    if server.id != model.server?.id && secretServer != nil && !Secrets.saved(in: model.draft).isEmpty {
      model.problem = "Remove the saved keys before switching machines."
      return
    }
    if !scratch {
      let current = model.project(model.composerProject)
      let projects = server.shell.projects.filter { !$0.isArchived && !$0.isScratch }
      if let next = projects.first(where: { $0.repository != nil && $0.repository == current?.repository }) ?? projects.first {
        model.moveDraft(to: next.ref)
        popup = nil
        return
      }
    }
    Task {
      do {
        guard let result = try await server.connection?.call("projects.ensureScratch"), let id = result["projectId"]?.string else {
          throw ComposeError("Couldn’t open a thread without a project.")
        }
        model.moveDraft(to: Ref(server: server.id, id: id))
        model.inNewWorktree = false
        popup = nil
      } catch { model.problem = error.localizedDescription }
    }
  }
}

extension AppModel {
  var picked: Agent.Model? { server?.agent(choice?.agentId)?.models.first { $0.id == choice?.model } }
  var effort: Agent.Option? { picked?.options.first { $0.isReasoning && !$0.choices.isEmpty } }
  func value(_ option: Agent.Option) -> String {
    choice?.options[option.id]?.string ?? option.choices.first(where: \.isDefault)?.id ?? ""
  }
  func setOption(_ id: String, _ value: JSON?) {
    guard var selected = choice else { return }
    selected.options[id] = value
    choice = selected
  }
}

struct StartOptions: View {
  @Environment(AppModel.self) private var model
  let draft: Draft

  var body: some View {
    HStack(spacing: 2) {
      Button(model.server?.name ?? "Machine", systemImage: "desktopcomputer") { draft.popup = "composer.host" }
        .popover(isPresented: draft.popover("composer.host")) {
          let isScratch = model.project(model.composerProject)?.isScratch == true
          VStack(alignment: .leading, spacing: 8) {
            ForEach(model.servers) { server in
              choice(server.name, isChosen: server.id == model.server?.id) { draft.chooseMachine(server, scratch: isScratch, model: model) }
                .disabled(server.status != .online)
            }
            Divider()
            choice("No Project", isChosen: isScratch) {
              if let server = model.server ?? model.servers.first { draft.chooseMachine(server, scratch: true, model: model) }
            }
          }.buttonStyle(.borderless).padding().frame(width: 220)
        }
      if model.project(model.composerProject)?.isScratch != true, draft.isRepo != false {
        Button(draft.worktree == nil ? model.inNewWorktree ? "New Worktree" : "Current Checkout" : "Worktree",
          systemImage: "folder.badge.gearshape") { draft.popup = "composer.workspace" }
        Button(draft.startingPoint(model),
          systemImage: "arrow.triangle.branch") { draft.popup = "composer.branch" }
          .popover(isPresented: draft.popover("composer.workspace", "composer.branch", "composer.previousWorktree")) {
            WorkspacePicker(draft: draft)
          }
      }
      Spacer(minLength: 0)
    }.lineLimit(1).font(.callout).padding(.horizontal, 8)
  }

  private func choice(_ title: String, isChosen: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label { Text(title) } icon: { Image(systemName: "checkmark").opacity(isChosen ? 1 : 0) }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
    }
    .foregroundStyle(.primary).accessibilityAddTraits(isChosen ? .isSelected : [])
  }
}

private struct WorkspacePicker: View {
  @Environment(AppModel.self) private var model
  let draft: Draft
  @State private var found: [JSON]?
  @State private var query = ""
  @State private var loading = true
  @State private var failed = false
  @State private var total = 0
  @State private var isCreating = false
  @FocusState private var focus: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker("Workspace", selection: Binding(get: { draft.worktree != nil || draft.popup == "composer.previousWorktree" ? 2 : model.inNewWorktree ? 1 : 0 },
        set: { value in
          model.inNewWorktree = value == 1
          draft.worktree = nil
          draft.branch = nil
          draft.popup = value == 2 ? "composer.previousWorktree" : "composer.branch"
        })) {
        Text("Current Checkout").tag(0)
        Text("New Worktree").tag(1)
        Text("Earlier").tag(2)
      }.pickerStyle(.segmented).labelsHidden()
      SearchField("Search Branches", text: $query, focus: $focus)
      if failed { Button("Retry") { Task { await load() } } }
      else if shown.isEmpty {
        if loading { ProgressView().controlSize(.small) } else { Text("No matching branches").foregroundStyle(.secondary) }
      }
      else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(shown, id: \.self) { ref in
              Button {
                let previous = draft.popup == "composer.previousWorktree"
                draft.worktree = previous ? ref["worktreePath"]?.string : nil
                draft.branch = previous ? nil : ref["name"]?.string
                draft.popup = nil
              } label: {
                Label(ref["name"]?.string ?? "", systemImage: ref["current"] == true ? "checkmark" : "arrow.triangle.branch")
                  .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
              }
            }
          }
        }.frame(maxHeight: 220)
      }
      if let newName {
        Button("Create Branch “\(newName)”", systemImage: "plus") { create(newName) }.disabled(isCreating)
      }
      if total > shown.count, !shown.isEmpty { Text("Showing \(shown.count) of \(total). Search for the others.").font(.caption).foregroundStyle(.secondary) }
      Button("Use Current Branch") { draft.branch = nil; draft.worktree = nil; draft.popup = nil }
    }
    .buttonStyle(.borderless).frame(width: 340).padding().onAppear { focus = true }.task(id: query) { await load() }
  }

  var shown: [JSON] {
    (found ?? (query.isEmpty ? draft.refs : [])).filter { ref in
      if draft.popup == "composer.previousWorktree" {
        return ref["worktreePath"]?.string != nil && ref["worktreePath"]?.string != model.folder
      }
      return model.inNewWorktree || ref["isRemote"] != true
    }
  }

  /// A branch of this name can be made where the thread will work in the folder itself.
  private var newName: String? {
    let name = query.trimmingCharacters(in: .whitespaces).replacing(/\s+/, with: "-")
    guard !name.isEmpty, !loading, !failed, !model.inNewWorktree, draft.popup == "composer.branch", !(found ?? []).contains(where: { $0["name"]?.string == name }) else { return nil }
    return name
  }

  private func create(_ name: String) {
    guard let folder = model.folder, let connection = model.server?.connection else { return }
    isCreating = true
    Task {
      defer { isCreating = false }
      do {
        let result = try await connection.call("vcs.createRef", ["cwd": JSON(folder), "refName": JSON(name), "switchRef": true])
        draft.branch = result["refName"]?.string ?? name
        draft.currentBranch = draft.branch
        draft.popup = nil
      } catch { model.problem = "Couldn’t create the branch. \(error.localizedDescription)" }
    }
  }

  func load() async {
    guard let folder = model.folder else { loading = false; return }
    loading = true
    failed = false
    do {
      try await Task.sleep(for: .milliseconds(120))
      var input = ["cwd": JSON(folder)]
      if !query.isEmpty { input["query"] = JSON(query) }
      let reply = try await model.server?.connection?.call("vcs.listRefs", .object(input))
      try Task.checkCancellation()
      let refs = reply?["refs"]?.array ?? []
      found = refs
      total = reply?["totalCount"]?.int ?? refs.count
      if let current = refs.first(where: { $0["current"] == true })?["name"]?.string { draft.currentBranch = current }
    } catch { if Task.isCancelled { return }; failed = true }
    loading = false
  }
}

extension Draft {
  /// What a new thread starts from.
  func startingPoint(_ model: AppModel) -> String {
    if let worktree { return (worktree as NSString).lastPathComponent }
    guard let name = branch ?? model.git?.branch ?? currentBranch else { return "Branch" }
    return model.inNewWorktree ? "From \(name)" : name
  }

  private static let ultrathink = "Ultrathink:\n"

  /// The level that is on. One that is asked for with words counts for as long as they are in the message.
  func level(_ option: Agent.Option, _ model: AppModel) -> String? {
    if model.draft.hasPrefix(Self.ultrathink), let worded = worded(option, model).first { return worded }
    let value = model.value(option)
    return value.isEmpty ? nil : value
  }

  func set(_ option: Agent.Option, to value: String, _ model: AppModel) {
    let isWorded = worded(option, model).contains(value)
    if model.draft.hasPrefix(Self.ultrathink) { if !isWorded { model.draft.removeFirst(Self.ultrathink.count) } } else if isWorded { model.draft = Self.ultrathink + model.draft }
    if !isWorded { model.setOption(option.id, value.isEmpty ? nil : JSON(value)) }
  }

  /// The levels that are words to write into the message.
  private func worded(_ option: Agent.Option, _ model: AppModel) -> Set<String> {
    guard let choice = model.choice else { return [] }
    let described = details(choice.agentId, choice.model)?["capabilities"]?["optionDescriptors"]?.array?
      .first { $0["id"]?.string == option.id }
    return Set(described?["promptInjectedValues"]?.array?.compactMap(\.string) ?? [])
  }
}
