import O2Core
import SwiftUI
import T3Kit

extension Draft {
  func popover(_ names: String...) -> Binding<Bool> {
    Binding(get: { names.contains(self.popup ?? "") }, set: { if !$0 && names.contains(self.popup ?? "") { self.popup = nil } })
  }

  func switchAgent(_ delta: Int, model: AppModel) {
    var tabs = (model.server?.agents ?? []).filter { $0.isReady && !$0.models.isEmpty }.map(\.id)
    if !Self.favorites.isEmpty { tabs.insert("favorites", at: 0) }
    guard !tabs.isEmpty else { return }
    let index = tabs.firstIndex(of: providerId ?? model.choice?.agentId ?? "") ?? 0
    providerId = tabs[(index + delta + tabs.count) % tabs.count]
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

struct ModelButton: View {
  @Environment(AppModel.self) private var model
  let draft: Draft

  var body: some View {
    let extra = draft.additional.count
    let name = model.picked?.name ?? model.choice?.model ?? "Model"
    let level = model.effort.map { effort in draft.level(effort, model).flatMap { id in effort.choices.first { $0.id == id } }?.label ?? effort.label }
    let window = model.picked?.options.first { $0.id == "contextWindow" }.flatMap { option in option.choices.first { $0.id == model.value(option) }?.label }
    let isFast = model.choice?.options["fastMode"]?.bool == true
    let effort = [level, window].compactMap(\.self).joined(separator: " · ")
    Button { draft.popup = "modelPicker.toggle" } label: {
      HStack(spacing: 5) {
        if let agent = model.server?.agent(model.choice?.agentId) { AgentMark(driver: agent.driver, name: agent.name) }
        Text(name + (extra > 0 ? " +\(extra)" : "")).foregroundStyle(.primary)
        if isFast { Image(systemName: "bolt.fill").imageScale(.small).foregroundStyle(.secondary) }
        if !effort.isEmpty { Text(effort).foregroundStyle(.secondary).layoutPriority(1) }
      }
    }
    .lineLimit(1).truncationMode(.middle).help("Choose a model, how hard it thinks and what it may do (⇧⌘M)")
    .accessibilityLabel("Model, \(name)" + (effort.isEmpty ? "" : ", \(effort)") + (isFast ? ", fast" : "") + (extra > 0 ? " and \(extra) more" : ""))
    .popover(isPresented: draft.popover("modelPicker.toggle")) { ModelPicker(draft: draft) }
  }
}

struct Options: View {
  @Environment(AppModel.self) private var model
  let draft: Draft
  /// Every choice at once, where there is room, instead of a menu to open first.
  var isOpen = false

  var body: some View {
    let options = model.picked?.options ?? []
    if options.isEmpty { Text("This model has no options.").foregroundStyle(.secondary) }
    ForEach(options) { option in
      if isOpen, !option.choices.isEmpty { picker(option).pickerStyle(.radioGroup) }
      else if option.choices.isEmpty {
        Toggle(option.label, isOn: Binding(get: { model.choice?.options[option.id]?.bool ?? false },
          set: { model.setOption(option.id, .bool($0)) }))
      } else {
        picker(option)
      }
    }
  }

  private func picker(_ option: Agent.Option) -> some View {
    Picker(option.label, selection: Binding(get: { draft.level(option, model) ?? "" }, set: { draft.set(option, to: $0, model) })) {
      if !option.choices.contains(where: \.isDefault) { Text("Default").tag("") }
      ForEach(option.choices) { Text($0.isDefault ? "\($0.label) (default)" : $0.label).tag($0.id) }
    }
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

private struct ModelPicker: View {
  private static let favoritesTab = "favorites"

  struct Entry: Identifiable {
    var agent: Agent
    var option: Agent.Model
    var id: String { agent.id + "/" + option.id }
  }

  @Environment(AppModel.self) private var model
  @Bindable var draft: Draft
  @State private var query = ""
  @State private var selected = 0
  /// Nil until the person chooses: open when the model in use is an older one.
  @State private var olderShown: Bool?
  @State private var favorites = Draft.favorites
  @FocusState private var focus: Bool

  private var ready: [Agent] { (model.server?.agents ?? []).filter { $0.isReady && !$0.models.isEmpty } }
  /// As in T3, a thread stays with the kind of agent it started with.
  private var agents: [Agent] {
    guard let id = model.selectedThread?.model?.agentId, let driver = model.server?.agent(id)?.driver else { return ready }
    return ready.filter { $0.driver == driver }
  }
  private var all: [Entry] { agents.flatMap { agent in agent.models.map { Entry(agent: agent, option: $0) } } }
  private var tab: String { draft.providerId ?? (all.contains { favorites.contains($0.id) } ? Self.favoritesTab : model.choice?.agentId ?? agents.first?.id ?? "") }
  private var showsOlder: Bool {
    olderShown ?? all.contains { $0.agent.id == tab && $0.agent.id == model.choice?.agentId && $0.option.id == model.choice?.model && isOlder($0) }
  }
  /// The agents that are turned on but can't work, with why.
  private var unready: [(id: String, name: String, reason: String)] {
    (model.server?.agents ?? []).filter { agent in !agent.isReady || agent.models.isEmpty }.compactMap { agent in
      guard let provider = draft.provider(agent.id), provider["enabled"]?.bool == true else { return nil }
      let reason = provider["installed"]?.bool == false ? "not installed" : provider["auth"]?["status"]?.string == "unauthenticated" ? "not signed in" : "not available"
      return (agent.id, agent.name, reason)
    }
  }
  private var searching: Bool { !query.allSatisfy(\.isWhitespace) }

  private func isOlder(_ entry: Entry) -> Bool {
    draft.details(entry.agent.id, entry.option.id)?["isLegacy"]?.bool == true && !favorites.contains(entry.id)
  }

  /// The rows as they stand, which the arrows and ⌘1–9 count.
  private var rows: [Entry] {
    if searching {
      return Search.models(all, query: query) { entry in
        var value = draft.searchable(entry.agent, entry.option)
        value.isFavorite = favorites.contains(entry.id)
        return value
      }
    }
    if tab == Self.favoritesTab { return all.filter { favorites.contains($0.id) } }
    let own = all.filter { $0.agent.id == tab }
    let current = own.filter { !isOlder($0) }
    let ordered = current.filter { favorites.contains($0.id) } + current.filter { !favorites.contains($0.id) }
    return showsOlder ? ordered + own.filter(isOlder) : ordered
  }

  var body: some View {
    let rows = rows
    VStack(alignment: .leading, spacing: 10) {
      SearchField("Search Models", text: $query, focus: $focus)
        .onSubmit { if let entry = rows[safe: selected] { select(entry) } }
        .onKeyPress(.downArrow) { move(1, rows.count) }
        .onKeyPress(.upArrow) { move(-1, rows.count) }
      if !searching && (agents.count > 1 || !favorites.isEmpty) {
        Picker("Agent", selection: Binding(get: { tab }, set: { draft.providerId = $0 })) {
          if !favorites.isEmpty || tab == Self.favoritesTab { Label("Favorites", systemImage: "star").tag(Self.favoritesTab) }
          ForEach(agents) { Text($0.name).tag($0.id) }
          ForEach(unready, id: \.id) { Text("\($0.name) (\($0.reason))").tag($0.id).selectionDisabled() }
        }.labelsHidden().accessibilityLabel("Agent")
      }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in row(entry, index) }
            if rows.isEmpty {
              Text(searching ? "No matching models" : "No favorites yet").foregroundStyle(.secondary).padding(.horizontal, 6)
            }
            if !searching && all.contains(where: { $0.agent.id == tab && isOlder($0) }) {
              Button(showsOlder ? "Hide Older Models" : "Show Older Models", systemImage: showsOlder ? "chevron.up" : "chevron.down") { olderShown = !showsOlder }
                .foregroundStyle(.secondary).padding(.horizontal, 6).frame(height: 26)
            }
          }
        }
        .onChange(of: selected) { _, value in if let entry = rows[safe: value] { proxy.scrollTo(entry.id) } }
      }
      .frame(height: min(max(CGFloat(rows.count) * 28 + 4, 84), 224))
      if !searching {
        if agents.count < ready.count { Text("Start a new thread to use another agent.").font(.callout).foregroundStyle(.secondary) }
        limits
      }
      Divider()
      Options(draft: draft)
      Divider()
      Permissions(draft: draft)
    }
    .frame(width: 340).padding().buttonStyle(.borderless).toggleStyle(.switch)
    .onAppear { focus = true }.onDisappear { draft.providerId = nil }
    .onChange(of: query) { selected = 0 }
    .onChange(of: draft.providerId) { selected = 0; olderShown = nil }
  }

  private func move(_ delta: Int, _ count: Int) -> KeyPress.Result {
    if count > 0 { selected = (selected + delta + count) % count }
    return .handled
  }

  /// How much of the agent's allowance is left, where the server can tell.
  @ViewBuilder private var limits: some View {
    let showsUsed = Choices.shared.showsUsedLimits
    let windows = draft.provider(tab)?["usageLimits"]?["windows"]?.array ?? []
    ForEach(windows, id: \.self) { window in
      if let label = window["label"]?.string, let used = window["usedPercent"]?.int {
        let left = max(0, 100 - used)
        ProgressView(value: Double(showsUsed ? 100 - left : left), total: 100) {
          HStack {
            Text(label)
            Spacer()
            Text(showsUsed ? "\(100 - left)% used" : "\(left)% left").foregroundStyle(.secondary)
          }.font(.caption)
        }
        .accessibilityLabel("\(label) limit").accessibilityValue(showsUsed ? "\(100 - left) percent used" : "\(left) percent left")
      }
    }
  }

  private func select(_ entry: Entry) {
    draft.additional.removeAll { $0.agentId == entry.agent.id && $0.model == entry.option.id }
    if model.choice?.agentId != entry.agent.id || model.choice?.model != entry.option.id {
      model.choice = ModelChoice(agentId: entry.agent.id, model: entry.option.id)
    }
    draft.popup = nil
  }

  private func row(_ entry: Entry, _ index: Int) -> some View {
    let current = model.choice?.agentId == entry.agent.id && model.choice?.model == entry.option.id
    let extra = draft.additional.firstIndex { $0.agentId == entry.agent.id && $0.model == entry.option.id }
    let favorite = favorites.contains(entry.id)
    let namesAgent = searching || tab == Self.favoritesTab
    return HStack(spacing: 8) {
      Button { select(entry) } label: {
        HStack(spacing: 6) {
          Image(systemName: "checkmark").opacity(current ? 1 : 0).accessibilityHidden(true)
          Text(entry.option.name).lineLimit(1).truncationMode(.middle).layoutPriority(1)
          if namesAgent { Text(entry.agent.name).foregroundStyle(.secondary).lineLimit(1) }
          Spacer(minLength: 4)
          if index < 9 { Text("⌘\(index + 1)").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true) }
        }.contentShape(.rect)
      }
      .foregroundStyle(.primary)
      .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command) : nil)
      .accessibilityLabel(namesAgent ? "\(entry.option.name), \(entry.agent.name)" : entry.option.name)
      .accessibilityAddTraits(current ? .isSelected : [])
      if model.composingNew && !current {
        Button(extra == nil ? "Also Start With \(entry.option.name)" : "Don’t Start With \(entry.option.name)",
          systemImage: extra == nil ? "plus.circle" : "checkmark.circle.fill") {
          if let extra { draft.additional.remove(at: extra) }
          else { draft.additional.append(ModelChoice(agentId: entry.agent.id, model: entry.option.id)) }
        }.labelStyle(.iconOnly).help("Start a separate thread for each selected model")
      }
      Button(favorite ? "Remove \(entry.option.name) From Favorites" : "Add \(entry.option.name) to Favorites",
        systemImage: favorite ? "star.fill" : "star") {
        favorites.formSymmetricDifference([entry.id])
        if !AppModel.isStudio { UserDefaults.standard.set(Array(favorites), forKey: "composer.favorites") }
      }.labelStyle(.iconOnly).help(favorite ? "Remove from favorites" : "Add to favorites")
    }
    .padding(.horizontal, 6).frame(height: 26)
    .background(index == selected && searching ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
    .id(entry.id)
  }
}
