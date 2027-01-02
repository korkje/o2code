import O2Core
import SwiftUI
import T3Kit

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
    .popover(isPresented: draft.popover("modelPicker.toggle", "composer.effort")) { ModelPicker(draft: draft) }
  }
}

extension Draft {
  static let favoritesTab = "favorites"

  /// The agents to choose from. As in T3, a thread stays with the kind of agent it started with.
  func agents(_ model: AppModel) -> [Agent] {
    let ready = (model.server?.agents ?? []).filter { $0.isReady && !$0.models.isEmpty }
    guard let id = model.selectedThread?.model?.agentId, let driver = model.server?.agent(id)?.driver else { return ready }
    return ready.filter { $0.driver == driver }
  }

  /// Whose models the picker lists: what the person chose, else the favorites, else the agent in use.
  func tab(_ model: AppModel) -> String {
    let agents = agents(model)
    let hasFavorites = agents.contains { agent in agent.models.contains { Self.favorites.contains(agent.id + "/" + $0.id) } }
    let inUse = agents.first { $0.id == model.choice?.agentId } ?? agents.first
    return providerId ?? (hasFavorites ? Self.favoritesTab : inUse?.id ?? "")
  }

  func switchAgent(_ delta: Int, model: AppModel) {
    let tabs = [Self.favoritesTab] + agents(model).map(\.id)
    let index = tabs.firstIndex(of: tab(model)) ?? 0
    providerId = tabs[(index + delta + tabs.count) % tabs.count]
  }
}

/// Agents, their models and how hard the chosen one thinks, side by side. The size never changes,
/// so nothing moves under the pointer while looking around.
private struct ModelPicker: View {
  private enum Pane { case agents, models, levels }

  private struct Entry: Identifiable {
    var agent: Agent
    var option: Agent.Model
    var id: String { agent.id + "/" + option.id }
  }

  private struct Unready: Identifiable {
    var agent: Agent
    var reason: String
    var id: String { agent.id }
  }

  @Environment(AppModel.self) private var model
  @Bindable var draft: Draft
  @State private var query = ""
  @State private var pane = Pane.models
  /// The lit row of the pane the keyboard is in, which the pointer moves too.
  @State private var lit: Int?
  /// Where the pointer was when a key last moved the light, since a list that scrolls under it is no choice.
  @State private var pointer: NSPoint?
  /// Nil until the person chooses: open when the model in use is an older one.
  @State private var olderShown: Bool?
  @State private var favorites = Draft.favorites
  @FocusState private var focus: Bool

  private var agents: [Agent] { draft.agents(model) }
  private var all: [Entry] { agents.flatMap { agent in agent.models.map { Entry(agent: agent, option: $0) } } }
  private var tab: String { draft.tab(model) }
  private var searching: Bool { !query.allSatisfy(\.isWhitespace) }
  private var hasOlder: Bool { !searching && all.contains { $0.agent.id == tab && isOlder($0) } }
  private var showsOlder: Bool { olderShown ?? all.contains { $0.agent.id == tab && isCurrent($0) && isOlder($0) } }

  private func isCurrent(_ entry: Entry) -> Bool { model.choice?.agentId == entry.agent.id && model.choice?.model == entry.option.id }
  private func isOlder(_ entry: Entry) -> Bool {
    draft.details(entry.agent.id, entry.option.id)?["isLegacy"]?.bool == true && !favorites.contains(entry.id)
  }

  /// The agents that can't be used here, with why.
  private var unready: [Unready] {
    let usable = Set(agents.map(\.id))
    return (model.server?.agents ?? []).filter { !usable.contains($0.id) }.compactMap { agent in
      if agent.isReady, !agent.models.isEmpty { return Unready(agent: agent, reason: "start a new thread to use it") }
      guard let provider = draft.provider(agent.id), provider["enabled"]?.bool == true else { return nil }
      let reason = provider["installed"]?.bool == false ? "not installed" : provider["auth"]?["status"]?.string == "unauthenticated" ? "not signed in" : "not available"
      return Unready(agent: agent, reason: reason)
    }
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
    if tab == Draft.favoritesTab { return all.filter { favorites.contains($0.id) } }
    let own = all.filter { $0.agent.id == tab }
    let current = own.filter { !isOlder($0) }
    let ordered = current.filter { favorites.contains($0.id) } + current.filter { !favorites.contains($0.id) }
    return showsOlder ? ordered + own.filter(isOlder) : ordered
  }

  private var levels: [Agent.Option.Choice] {
    guard let effort = model.effort else { return [] }
    return (effort.choices.contains(where: \.isDefault) ? [] : [.init(id: "", label: "Default", isDefault: false)]) + effort.choices
  }

  var body: some View {
    let rows = rows
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        rail.frame(width: 46).background(.primary.opacity(0.03))
        Divider()
        VStack(spacing: 0) {
          search(rows).frame(height: 40).padding(.horizontal, 12)
          Divider().padding(.horizontal, 12)
          list(rows)
          limits
        }.frame(width: 300)
        Divider()
        options(names: !rows.contains(where: isCurrent)).frame(width: 176)
      }.frame(height: 336)
      Divider()
      footer.frame(height: 40).padding(.horizontal, 10)
    }
    .buttonStyle(.plain)
    .onAppear {
      focus = true
      enter(draft.popup == "composer.effort" ? .levels : .models)
    }
    .onDisappear { draft.providerId = nil }
    .onChange(of: query) {
      pane = .models
      lit = searching ? 0 : nil
    }
    .onChange(of: draft.providerId) {
      query = ""
      olderShown = nil
      if pane == .agents { lit = nil } else { enter(.models) }
    }
    .onChange(of: draft.popup) { _, name in if name != nil { enter(name == "composer.effort" ? .levels : .models) } }
  }

  // MARK: - Agents

  private var rail: some View {
    ScrollView {
      VStack(spacing: 4) {
        tabButton(Draft.favoritesTab, "Favorites") { Image(systemName: "star.fill").font(.system(size: 14)).foregroundStyle(.secondary) }
        Divider().padding(.horizontal, 4).padding(.vertical, 2)
        ForEach(agents) { agent in tabButton(agent.id, agent.name) { mark(agent, size: 18) } }
        ForEach(unready) { item in
          Button {} label: { mark(item.agent, size: 18).frame(width: 34, height: 34) }.disabled(true).opacity(0.35)
            .help("\(item.agent.name): \(item.reason)").accessibilityLabel("\(item.agent.name), \(item.reason)")
        }
      }.padding(6)
    }.scrollIndicators(.never)
  }

  private func tabButton(_ id: String, _ name: String, @ViewBuilder icon: () -> some View) -> some View {
    let isOn = !searching && tab == id
    return Button {
      query = ""
      pane = .models
      draft.providerId = id
    } label: { icon().frame(width: 34, height: 34) }
      .buttonStyle(RowStyle(isLit: false, isOn: isOn, isOutlined: isOn && pane == .agents))
      .help(name).accessibilityLabel(name).accessibilityAddTraits(isOn ? .isSelected : [])
  }

  /// The logo, with letters where more than one account of the same agent is set up.
  private func mark(_ agent: Agent, size: CGFloat) -> some View {
    AgentMark(driver: agent.driver, name: agent.name, size: size).overlay(alignment: .bottomTrailing) {
      if let badge = agent.badge(among: agents + unready.map(\.agent)) {
        Text(badge).font(.system(size: size > 16 ? 8 : 7, weight: .bold)).padding(.horizontal, 2).frame(minWidth: size * 0.55)
          .background(.background, in: .rect(cornerRadius: 3)).offset(x: 5, y: 4).accessibilityHidden(true)
      }
    }
  }

  // MARK: - Models

  private func search(_ rows: [Entry]) -> some View {
    HStack(spacing: 7) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField("Search Models", text: $query, prompt: Text("Search Models")).textFieldStyle(.plain).labelsHidden().focused($focus)
        .onSubmit { press(rows) }
        .onKeyPress(.downArrow) { move(1, rows) }
        .onKeyPress(.upArrow) { move(-1, rows) }
        .onKeyPress(.rightArrow) { step(1) }
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.escape) {
          if query.isEmpty { draft.popup = nil } else { query = "" }
          return .handled
        }
      if !query.isEmpty {
        Button("Clear", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly).foregroundStyle(.secondary).help("Clear")
      }
    }
  }

  private func list(_ rows: [Entry]) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 1) {
          ForEach(Array(rows.enumerated()), id: \.element.id) { index, entry in row(entry, index) }
          if hasOlder {
            Button { olderShown = !showsOlder } label: {
              Text(showsOlder ? "Show Fewer" : "Show Older Models").foregroundStyle(.secondary)
                .padding(.leading, 32).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            }
            .buttonStyle(RowStyle(isLit: pane == .models && lit == rows.count)).id(rows.count).onHover { point($0, .models, rows.count) }
          }
        }.padding(8)
      }
      .scrollBounceBehavior(.basedOnSize)
      .overlay {
        if rows.isEmpty, !hasOlder {
          VStack(spacing: 4) {
            Text(searching ? "No Matching Models" : tab == Draft.favoritesTab ? "No Favorites Yet" : "No Models").foregroundStyle(.secondary)
            if !searching, tab == Draft.favoritesTab { Text("Point at a model and click its star.").font(.callout).foregroundStyle(.tertiary) }
          }
        }
      }
      .onChange(of: lit) { _, value in
        guard pane == .models, pointer != nil, let value else { return }
        if let entry = rows[safe: value] { proxy.scrollTo(entry.id) } else { proxy.scrollTo(value) }
      }
      .onAppear { if let entry = rows.first(where: isCurrent) { proxy.scrollTo(entry.id) } }
    }
  }

  private func row(_ entry: Entry, _ index: Int) -> some View {
    let details = draft.details(entry.agent.id, entry.option.id)
    let extra = draft.additional.firstIndex { $0.agentId == entry.agent.id && $0.model == entry.option.id }
    let isFavorite = favorites.contains(entry.id)
    let isLit = pane == .models && lit == index
    let current = isCurrent(entry)
    return Button {
      if model.composingNew, !current, NSApp.currentEvent?.modifierFlags.contains(.shift) == true { toggle(entry) } else { select(entry) }
    } label: {
      HStack(spacing: 8) {
        mark(entry.agent, size: 16).frame(width: 16)
        VStack(alignment: .leading, spacing: 1) {
          HStack(spacing: 6) {
            Text(entry.option.name).lineLimit(1).truncationMode(.middle)
            if current { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).accessibilityHidden(true) }
            if let maker = details?["subProvider"]?.string { Text(maker).font(.callout).foregroundStyle(.tertiary).lineLimit(1).fixedSize() }
            if details?["badge"]?.string == "new" {
              Text("New").font(.caption2.weight(.semibold)).foregroundStyle(.tint).padding(.horizontal, 5).padding(.vertical, 1)
                .background(.tint.opacity(0.15), in: .capsule).fixedSize()
            }
          }
          if let notice = details?["notice"]?.string { Text(notice).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        // The same with and without the marks, so nothing moves under the pointer.
        Spacer(minLength: model.composingNew && !current ? 42 : 20)
        Text(index < 9 ? "⌘\(index + 1)" : "").font(.callout).foregroundStyle(.tertiary).frame(width: 24, alignment: .trailing).accessibilityHidden(true)
      }.padding(.horizontal, 8).padding(.vertical, 5).frame(minHeight: 30)
    }
    .buttonStyle(RowStyle(isLit: isLit))
    .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command) : nil)
    .accessibilityLabel("\(entry.option.name), \(entry.agent.name)").accessibilityAddTraits(current ? .isSelected : [])
    // Beside the row's own button, since a button in a button gets no clicks.
    .overlay(alignment: .trailing) {
      HStack(spacing: 2) {
        if model.composingNew, !current, isLit || extra != nil {
          Button(extra == nil ? "Also Start With \(entry.option.name)" : "Don’t Start With \(entry.option.name)",
            systemImage: extra == nil ? "plus.circle" : "checkmark.circle.fill") { toggle(entry) }
            .buttonStyle(MarkStyle(color: extra == nil ? nil : .accentColor)).help("Start a separate thread for each model (⇧-click)")
        }
        if isLit || isFavorite && tab != Draft.favoritesTab {
          Button(isFavorite ? "Remove \(entry.option.name) From Favorites" : "Add \(entry.option.name) to Favorites",
            systemImage: isFavorite ? "star.fill" : "star") {
            favorites.formSymmetricDifference([entry.id])
            Draft.favorites = favorites
          }.buttonStyle(MarkStyle(color: isFavorite ? .yellow : nil)).help(isFavorite ? "Remove from favorites" : "Add to favorites")
        }
      }.padding(.trailing, 36)
    }
    .onHover { point($0, .models, index) }.id(entry.id)
  }

  /// How much of the agent's allowance is left, where the server can tell.
  @ViewBuilder private var limits: some View {
    let showsUsed = Choices.shared.showsUsedLimits
    let windows = (draft.provider(tab == Draft.favoritesTab ? model.choice?.agentId : tab)?["usageLimits"]?["windows"]?.array ?? []).compactMap { window in
      window["label"]?.string.flatMap { label in
        window["usedPercent"]?.int.map { used in "\(label) \(showsUsed ? min(100, used) : max(0, 100 - used))%" }
      }
    }
    if !searching, !windows.isEmpty {
      let text = windows.joined(separator: "  ·  ") + (showsUsed ? " used" : " left")
      Divider().padding(.horizontal, 12)
      Text(text).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading).padding(.horizontal, 16).help(text).accessibilityLabel("Usage limits: \(text)")
    }
  }

  // MARK: - What the model can do

  /// `names` the model, for when it is not in the list beside this.
  private func options(names: Bool) -> some View {
    let all = model.picked?.options ?? []
    let others = all.filter { $0.id != model.effort?.id && !["fastMode", "serviceTier", "ultracode"].contains($0.id) }
    return VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        Text(model.effort?.label ?? (others.isEmpty ? "Effort" : "Options")).foregroundStyle(.secondary)
        if names, let name = model.picked?.name { Text(name).font(.caption).foregroundStyle(.tertiary) }
      }
        .lineLimit(1)
        .frame(height: 40).padding(.horizontal, 16).accessibilityAddTraits(.isHeader)
      Divider().padding(.horizontal, 12)
      ScrollView {
        VStack(spacing: 1) {
          ForEach(Array(levels.enumerated()), id: \.element.id) { index, choice in level(choice, index) }
          if !levels.isEmpty, !others.isEmpty { Divider().padding(.horizontal, 4).padding(.vertical, 5) }
          ForEach(others, content: other)
          if levels.isEmpty, others.isEmpty {
            Text("Nothing to choose").foregroundStyle(.tertiary).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
          }
        }.padding(8)
      }.scrollBounceBehavior(.basedOnSize)
    }
  }

  private func level(_ choice: Agent.Option.Choice, _ index: Int) -> some View {
    let isOn = choice.id == current
    return Button { set(choice) } label: {
      HStack(spacing: 6) {
        Text(choice.label).lineLimit(1)
        Spacer(minLength: 4)
        if isOn { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).accessibilityHidden(true) }
        else if choice.isDefault { Text("Default").font(.callout).foregroundStyle(.tertiary) }
      }.padding(.horizontal, 8).frame(minHeight: 30)
    }
    .buttonStyle(RowStyle(isLit: pane == .levels && lit == index)).help(choice.detail ?? "")
    .accessibilityLabel(choice.isDefault ? "\(choice.label), default" : choice.label).accessibilityAddTraits(isOn ? .isSelected : [])
    .onHover { point($0, .levels, index) }
  }

  @ViewBuilder private func other(_ option: Agent.Option) -> some View {
    if option.choices.isEmpty {
      Toggle(isOn: isOn(option)) { Text(option.label).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
        .toggleStyle(.switch).controlSize(.mini).padding(.horizontal, 8).frame(minHeight: 30)
    } else {
      let value = draft.level(option, model) ?? ""
      Menu {
        Picker(option.label, selection: chosen(option)) { choices(option) }.pickerStyle(.inline).labelsHidden()
      } label: {
        HStack(spacing: 6) {
          VStack(alignment: .leading, spacing: 1) {
            Text(option.label).font(.caption).foregroundStyle(.secondary)
            Text(option.choices.first { $0.id == value }?.label ?? "Default")
          }.lineLimit(1)
          Spacer(minLength: 4)
          Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
        }.padding(.horizontal, 8).frame(minHeight: 38)
      }
      .menuStyle(.button).menuIndicator(.hidden).buttonStyle(RowStyle(isLit: false))
      .accessibilityLabel(option.label)
    }
  }

  // MARK: - Speed and permissions

  private var footer: some View {
    let options = model.picked?.options ?? []
    return HStack(spacing: 8) {
      if let tier = options.first(where: { $0.id == "serviceTier" && !$0.choices.isEmpty }) {
        Picker(tier.label, selection: chosen(tier)) { choices(tier, marksDefault: false) }.pickerStyle(.segmented).labelsHidden().fixedSize()
      } else if let fast = options.first(where: { $0.id == "fastMode" }) {
        Picker("Speed", selection: isOn(fast)) {
          Text("Standard").tag(false)
          Text("Fast").tag(true)
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
      }
      if let ultracode = options.first(where: { $0.id == "ultracode" }) {
        Toggle(ultracode.label, isOn: isOn(ultracode)).toggleStyle(.button).buttonStyle(.bordered)
      }
      Spacer(minLength: 8)
      PermissionsMenu()
    }.controlSize(.small)
  }

  private func isOn(_ option: Agent.Option) -> Binding<Bool> {
    Binding(get: { model.choice?.options[option.id]?.bool ?? false }, set: { model.setOption(option.id, .bool($0)) })
  }

  private func chosen(_ option: Agent.Option) -> Binding<String> {
    Binding(get: { draft.level(option, model) ?? "" }, set: { draft.set(option, to: $0, model) })
  }

  @ViewBuilder private func choices(_ option: Agent.Option, marksDefault: Bool = true) -> some View {
    if !option.choices.contains(where: \.isDefault) { Text("Default").tag("") }
    ForEach(option.choices) { Text($0.isDefault && marksDefault ? "\($0.label) (default)" : $0.label).tag($0.id) }
  }

  // MARK: - Choosing

  private var current: String { model.effort.flatMap { draft.level($0, model) } ?? "" }

  /// Goes to a pane, with what is chosen there lit.
  private func enter(_ next: Pane) {
    pane = next == .levels && levels.isEmpty ? .models : next
    lit = switch pane {
    case .agents: nil
    case .models: rows.firstIndex(where: isCurrent) ?? 0
    case .levels: levels.firstIndex { $0.id == current } ?? 0
    }
  }

  private func point(_ isInside: Bool, _ pane: Pane, _ index: Int) {
    guard pointer != NSEvent.mouseLocation else { return }
    pointer = nil
    if isInside { (self.pane, lit) = (pane, index) } else if self.pane == pane, lit == index { lit = nil }
  }

  private func move(_ delta: Int, _ rows: [Entry]) -> KeyPress.Result {
    pointer = NSEvent.mouseLocation
    if pane == .agents {
      draft.switchAgent(delta, model: model)
      return .handled
    }
    let count = pane == .levels ? levels.count : rows.count + (hasOlder ? 1 : 0)
    if count > 0 { lit = lit.map { ($0 + delta + count) % count } ?? (delta > 0 ? 0 : count - 1) }
    return .handled
  }

  /// Left and right go between the panes where they have no letter to pass.
  private func step(_ delta: Int) -> KeyPress.Result {
    let caret = (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectedRange()
    let isAtEnd = query.isEmpty || caret == NSRange(location: query.utf16.count, length: 0)
    pointer = NSEvent.mouseLocation
    switch (pane, delta) {
    case (.levels, -1): enter(.models)
    case (.levels, _): break
    case (.agents, 1): enter(.models)
    case (.agents, _): break
    case (.models, 1) where isAtEnd:
      // The levels are those of the chosen model, so the lit one is chosen first.
      if let lit, let entry = rows[safe: lit], !isCurrent(entry) { select(entry) } else { enter(.levels) }
    case (.models, -1) where query.isEmpty: enter(.agents)
    default: return .ignored
    }
    return .handled
  }

  /// Return takes what is lit: first the model, then its level, and then it is done.
  private func press(_ rows: [Entry]) {
    focus = true
    switch pane {
    case .agents: enter(.models)
    case .models:
      if let lit, let entry = rows[safe: lit] {
        let isDone = isCurrent(entry)
        select(entry)
        if isDone || levels.isEmpty { draft.popup = nil }
      } else if lit == rows.count, hasOlder { olderShown = !showsOlder }
    case .levels:
      if let lit, let choice = levels[safe: lit] { set(choice) }
      draft.popup = nil
    }
  }

  private func set(_ choice: Agent.Option.Choice) {
    if let effort = model.effort { draft.set(effort, to: choice.id, model) }
  }

  /// The picker stays open, for what the model can do is right beside it.
  private func select(_ entry: Entry) {
    draft.additional.removeAll { $0.agentId == entry.agent.id && $0.model == entry.option.id }
    if !isCurrent(entry) { model.choice = ModelChoice(agentId: entry.agent.id, model: entry.option.id) }
    enter(.levels)
  }

  private func toggle(_ entry: Entry) {
    if let index = draft.additional.firstIndex(where: { $0.agentId == entry.agent.id && $0.model == entry.option.id }) { draft.additional.remove(at: index) }
    else { draft.additional.append(ModelChoice(agentId: entry.agent.id, model: entry.option.id)) }
  }
}

/// Names what the agent may do, with the other choices and what they mean in a menu.
private struct PermissionsMenu: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    Menu {
      ForEach(RuntimeMode.allCases, id: \.self) { mode in
        Toggle(isOn: Binding(get: { model.mode == mode }, set: { if $0 { model.mode = mode } })) {
          Image(systemName: mode.symbol)
          Text(mode.title)
          Text(mode.detail)
        }
      }
    } label: {
      HStack(spacing: 5) {
        Image(systemName: model.mode.symbol)
        Text(model.mode.title)
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .medium))
      }.font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8).frame(height: 26)
    }
    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(RowStyle(isLit: false)).fixedSize()
    .help("What the agent may do without asking").accessibilityLabel("Permissions, \(model.mode.title)")
  }
}

/// A row or tab that lights up under the pointer or the arrows.
private struct RowStyle: ButtonStyle {
  /// Nil where the pointer alone lights it.
  var isLit: Bool
  var isOn = false
  var isOutlined = false
  @State private var isHovered = false
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(.primary.opacity(configuration.isPressed ? 0.14 : isOn ? 0.1 : (isLit || isHovered) && isEnabled ? 0.07 : 0), in: .rect(cornerRadius: 7))
      .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor.opacity(isOutlined ? 0.7 : 0), lineWidth: 2) }
      .contentShape(.rect(cornerRadius: 7)).onHover { isHovered = $0 }
  }
}

/// A small mark on a row, such as its star.
private struct MarkStyle: ButtonStyle {
  var color: Color?
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.labelStyle(.iconOnly).font(.system(size: 12))
      .foregroundStyle(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(isHovered ? .primary : .secondary))
      .opacity(configuration.isPressed ? 0.6 : 1)
      .frame(width: 20, height: 22).contentShape(.rect).onHover { isHovered = $0 }
  }
}
