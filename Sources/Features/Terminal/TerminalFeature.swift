import AppKit
import O2Core
import SwiftUI
import T3Kit

package enum TerminalFeature: FeatureModule {
  static let actions: [(String, String, String, Bool)] = [
    ("new", "New Terminal", "n", false),
    ("split", "Split Side by Side", "d", false),
    ("splitVertical", "Split Stacked", "d", true),
    ("close", "Close Terminal", "w", false),
    ("next", "Next Terminal", "]", true),
    ("previous", "Previous Terminal", "[", true),
    ("clear", "Clear Terminal", "k", false)
  ]

  package static func add(to app: inout Extensions) {
    app.terminal = { AnyView(Drawer()) }
    app.panel(.terminal) { TerminalArea(panel: $0).id($0.id) }
    app.panelClosing[.terminal] = PanelClosing { panel, place, model in
      // T3's "Ask before closing a terminal" covers tabs too.
      let count = held(panel, place, model)?.ids.count ?? 0
      if count == 0 || !Choices.shared.asksBeforeClosingTerminal { return nil }
      return count == 1
        ? ("Close “\(panel.title)”?", "This stops the running process and permanently clears its history.")
        : ("Close \(count) Terminals?", "This stops their running processes and permanently clears their histories.")
    } closed: { panel, place, model in
      guard let held = held(panel, place, model) else { return }
      for id in held.ids { Placement.shared.end(id, of: held.ref.id, in: held.key, held.connection) }
    }
    app.overlay { DrawerMemory() }
    for (name, title, key, shift) in actions {
      app.commands.append(AppCommand(
        "terminal." + name, title, menu: .view, group: 45,
        shortcut: .init(key, shift ? [.command, .shift] : .command),
        isAvailable: { model in
          guard let screen = NSApp.keyWindow?.firstResponder as? Screen, screen.session?.model === model else { return false }
          return !name.hasPrefix("split") || screen.session?.tabs?.canSplit == true
        }
      ) { _ in (NSApp.keyWindow?.firstResponder as? Screen)?.run(name) })
    }
    // File > New and Close Window otherwise win before AppKit visits the View menu.
    NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
      // The find field is inside the terminal, so its keys are the terminal's too, as in T3.
      var view = event.window?.firstResponder as? NSView
      while let next = view, !(next is Screen) { view = next.superview }
      guard let screen = view as? Screen else { return event }
      if event.type == .flagsChanged {
        screen.hover(event.window?.mouseLocationOutsideOfEventStream ?? .zero, command: event.modifierFlags.contains(.command))
        return event
      }
      return screen.handle(event) ? nil : event
    }
    #if DEBUG
    TerminalStudio.add(to: &app)
    #endif
  }

  /// The terminals in a tab on the right, while their server can be told to end them.
  private static func held(_ panel: Panel, _ place: Destination, _ model: AppModel) -> (ids: [String], ref: Ref, key: String, connection: Connection)? {
    guard case .thread(let ref) = place, let server = model.server(ref.server), server.status == .online, let connection = server.connection else { return nil }
    let key = "\(ref.server) \(ref.id)"
    return (Placement.shared.panels[key]?[panel.id]?.ids ?? [], ref, key, connection)
  }
}

extension Screen {
  func run(_ name: String) {
    guard let session, let tabs = session.tabs else { return }
    switch name {
    case "new":
      // On the right each new terminal is a tab of the panel, as in T3.
      if tabs.panel == nil { tabs.add() } else { session.model?.show(Panel(.terminal, UUID().uuidString)) }
    case "split": tabs.add(stacked: false)
    case "splitVertical": tabs.add(stacked: true)
    case "close": tabs.askToClose(session)
    case "next": tabs.cycle(1)
    case "previous": tabs.cycle(-1)
    case "clear": clear()
    default: break
    }
  }

  /// Keys that must reach the terminal before the menu bar, or that T3 turns into other input.
  func handle(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
    let key = event.charactersIgnoringModifiers?.lowercased()
    if flags.contains(.command) && !flags.contains(.control) && !flags.contains(.option) {
      let shift = flags.contains(.shift)
      switch (key, shift) {
      case ("f", false): findText(); return true
      case ("g", _): find(shift ? .previous : .next); return true
      case ("e", false): find(.setFindString); return true
      default: break
      }
      for (name, _, char, shifted) in TerminalFeature.actions where shifted == shift {
        if key == char || (char == "[" && key == "{") || (char == "]" && key == "}") {
          run(name)
          return true
        }
      }
    }
    // The rest edits the command line, not the find field.
    guard window?.firstResponder === self, !hasMarkedText() else { return false }
    if flags == .command && event.keyCode == 51 {
      send(txt: "\u{15}")
      return true
    }
    if (flags == .option || flags == .command), (event.keyCode == 123 || event.keyCode == 124),
      terminalInputStateSnapshot()?.isAlternateBuffer == false {
      let left = event.keyCode == 123
      send(txt: flags == .option ? (left ? "\u{1b}b" : "\u{1b}f") : (left ? "\u{1}" : "\u{5}"))
      return true
    }
    if flags == [.command, .shift], event.keyCode == 115 || event.keyCode == 119 {
      scroll(toPosition: event.keyCode == 115 ? 0 : 1)
      return true
    }
    if flags == .shift, event.keyCode == 116 || event.keyCode == 121 {
      keyboardRouterScrollPage(up: event.keyCode == 116)
      return true
    }
    return false
  }
}

/// T3 keeps the drawer open or closed per thread; the window has one switch, so remember it here.
private struct DrawerMemory: View {
  @Environment(AppModel.self) var model
  @State private var seen: String?

  private struct Shown: Equatable {
    let thread: String?
    let open: Bool
  }

  var body: some View {
    let shown = Shown(thread: model.selectedThread.map { "\($0.ref.server) \($0.id)" }, open: model.showsTerminal)
    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
      .onChange(of: shown, initial: true) {
        guard let thread = shown.thread else { return }
        var open = Set(UserDefaults.standard.stringArray(forKey: "terminal.open") ?? [])
        if seen != thread {
          // A request belongs to the thread it was made in.
          if seen != nil { model.requestedTerminal = nil }
          seen = thread
          Placement.shared.arrived = .now
          model.showsTerminal = open.contains(thread)
        } else {
          if shown.open { open.insert(thread) } else { open.remove(thread) }
          UserDefaults.standard.set(open.sorted(), forKey: "terminal.open")
        }
      }
  }
}

private struct Drawer: View {
  @AppStorage("terminal.height") private var height = 280.0
  @State private var initial: CGFloat?
  @State private var limit = 580.0

  var body: some View {
    TerminalArea(panel: nil)
      .frame(height: min(limit, max(180, height)))
      .overlay(alignment: .top) {
        Capsule().fill(.tertiary).frame(width: 30, height: 3)
          .frame(maxWidth: .infinity).frame(height: 7).contentShape(Rectangle())
          .onHover { over in if over { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
          .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
            if initial == nil { initial = min(limit, height) }
            height = min(limit, max(180, (initial ?? height) - drag.translation.height))
          }.onEnded { _ in initial = nil })
          .accessibilityLabel("Terminal height")
          .accessibilityAdjustableAction { direction in height = min(limit, max(180, height + (direction == .increment ? 24 : -24))) }
      }
      .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { limit = max(180, $0 * 0.75) }
  }
}

private struct TerminalArea: View {
  @Environment(AppModel.self) var model
  let panel: Panel?

  var body: some View {
    if let thread = model.selectedThread, let project = model.project(thread.projectRef), let server = model.server {
      Terminals(launch: Launch(thread: thread.id, root: project.path, worktree: thread.worktree), server: server, panel: panel)
        .id(thread.ref)
    } else {
      ContentUnavailableView("Select a Thread", systemImage: "terminal", description: Text("Open a thread to use its terminals."))
    }
  }
}

private struct Terminals: View {
  @Environment(AppModel.self) var model
  let launch: Launch
  let server: Server
  let panel: Panel?
  @State private var tabs = Tabs()

  private var thread: String { "\(server.id) \(launch.thread)" }
  private var layoutKey: String { "terminal.layout.\(server.id).\(launch.thread).drawer" }
  private var openPanels: [Panel.ID] { model.panels.open.filter { $0.kind == .terminal }.map(\.id) }
  private var connection: Connection? { server.status == .online ? server.connection : nil }

  var body: some View {
    @Bindable var tabs = tabs
    VStack(spacing: 0) {
      bar
      if connection == nil {
        Label("Offline. Waiting to reconnect…", systemImage: "wifi.slash").padding(6)
      } else if let problem = tabs.problem {
        HStack {
          Text(problem).lineLimit(2)
          Button("Try Again") { tabs.retry += 1 }
        }.padding(6)
      }
      if let group = tabs.group {
        if group.items.count == 1 {
          panes(group)
        } else if group.stacked {
          VSplitView { panes(group) }
        } else {
          HSplitView { panes(group) }
        }
      } else if tabs.loaded {
        Spacer()
        Button("New Terminal") { tabs.add() }.disabled(connection == nil)
        Spacer()
      } else {
        Spacer()
        if connection != nil && tabs.problem == nil { ProgressView().controlSize(.small) }
        Spacer()
      }
    }
    .background(SwiftUI.Color(nsColor: .textBackgroundColor))
    .task(id: Subscription(connection: connection.map(ObjectIdentifier.init), attempt: tabs.retry)) {
      tabs.launch = launch
      tabs.thread = thread
      tabs.panel = panel?.id
      tabs.emptied = { [model, panel] in
        if let panel { model.close(panel) } else { model.showsTerminal = false }
      }
      tabs.placement.keep(thread, open: openPanels)
      if let connection {
        let saved = panel == nil ? UserDefaults.standard.data(forKey: layoutKey).flatMap { try? JSONDecoder().decode(TabLayout.self, from: $0) } : nil
        await tabs.follow(connection, preferred: panel?.value ?? "", saved: saved)
      }
    }
    .onChange(of: openPanels) {
      tabs.placement.keep(thread, open: openPanels)
      tabs.sync()
    }
    // A tab on the right takes terminals from the drawer and gives them back.
    .onChange(of: tabs.placement.panels[thread]) { if panel == nil { tabs.sync() } }
    .onChange(of: tabs.layout) {
      guard panel == nil, tabs.loaded else { return }
      UserDefaults.standard.set(try? JSONEncoder().encode(tabs.layout), forKey: layoutKey)
    }
    // The tab on the right carries the terminal's name.
    .onChange(of: tabs.current?.label, initial: true) {
      if let panel, let label = tabs.current?.label, panel.title != label, model.panels.selectedId == panel.id {
        model.show(Panel(.terminal, panel.value, title: label))
      }
    }
    // A project script or a worktree's setup asks for its terminal, which can be listed a moment later.
    .onChange(of: Request(id: model.requestedTerminal, here: tabs.loaded ? tabs.all.map(\.id) : []), initial: true) {
      guard let id = model.requestedTerminal else { return }
      if tabs.take(id) {
        model.requestedTerminal = nil
      } else if panel == nil, let holder = tabs.placement.holder(thread, of: id), let tab = model.panels.open.first(where: { $0.id == holder }) {
        // It is in a tab on the right, so that tab comes forward and takes the request.
        model.show(tab)
      }
    }
    .onChange(of: launch.worktree) { tabs.launch = launch }
    .alert("Close “\(tabs.closing?.label ?? "Terminal")”?", isPresented: Binding(
      get: { tabs.closing != nil }, set: { if !$0 { tabs.closing = nil } }
    ), presenting: tabs.closing) { item in
      Button("Close", role: .destructive) { tabs.close(item.id) }
      Button("Cancel", role: .cancel) {}
    } message: { _ in Text("This stops the running process and permanently clears its history.") }
  }

  private func panes(_ group: Group) -> some View {
    ForEach(group.items) { item in
      Pane(session: item, connection: connection, focus: tabs.selected == item.id ? tabs.focus : nil)
        .frame(minWidth: 72, maxWidth: .infinity, minHeight: 42, maxHeight: .infinity)
    }
  }

  private var bar: some View {
    HStack(spacing: 7) {
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: 3) {
            ForEach(tabs.groups) { group in
              ForEach(group.items) { item in
                Button {
                  tabs.select(item.id)
                } label: {
                  Label(item.label, systemImage: group.items.count == 1 ? "terminal" : group.stacked ? "rectangle.split.1x2" : "rectangle.split.2x1")
                    .lineLimit(1).padding(.horizontal, 7).padding(.vertical, 4)
                    .background(.quaternary.opacity(tabs.selected == item.id ? 1 : 0), in: .capsule)
                }
                .labelStyle(.titleAndIcon)
                .accessibilityAddTraits(tabs.selected == item.id ? .isSelected : [])
                .id(item.id)
                .contextMenu {
                  Button("Close Terminal…", role: .destructive) { tabs.askToClose(item) }
                }
              }
            }
          }
        }
        .scrollIndicators(.hidden)
        .onChange(of: tabs.selected) { if let id = tabs.selected { proxy.scrollTo(id) } }
      }
      Button("New Terminal", systemImage: "plus") {
        if panel == nil { tabs.add() } else { model.show(Panel(.terminal, UUID().uuidString)) }
      }.help("New Terminal (⌘N)")
        .disabled(!tabs.loaded || connection == nil)
      Button("Split Side by Side", systemImage: "rectangle.split.2x1") { tabs.add(stacked: false) }
        .help("Split Side by Side (⌘D)").disabled(!tabs.canSplit || connection == nil)
      Button("Split Stacked", systemImage: "rectangle.split.1x2") { tabs.add(stacked: true) }
        .help("Split Stacked (⇧⌘D)").disabled(!tabs.canSplit || connection == nil)
      Menu("Terminal Options", systemImage: "ellipsis") {
        Button("Find…", systemImage: "magnifyingglass") { tabs.current?.screen?.findText() }
        Button("Add Selection to Message", systemImage: "text.badge.plus") { tabs.current?.screen?.attachSelection() }
        Button("Clear Terminal", systemImage: "clear") { tabs.current?.screen?.clear() }
        Button("Clear Scrollback", systemImage: "text.badge.minus") { tabs.current?.screen?.clearHistory() }
        Divider()
        Button("Close Terminal…", systemImage: "trash", role: .destructive) { if let current = tabs.current { tabs.askToClose(current) } }
      }
      .menuIndicator(.hidden).fixedSize().disabled(tabs.current == nil || connection == nil)
      if panel == nil {
        Button("Hide Terminal", systemImage: "chevron.down") { model.showsTerminal = false }.help("Hide Terminal (⌘J)")
      }
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .font(.callout)
    .padding(.horizontal, 9).frame(height: 34)
  }
}

private struct Request: Equatable {
  let id: String?
  let here: [String]
}

private struct Subscription: Equatable {
  let connection: ObjectIdentifier?
  let attempt: Int
}

private struct Pane: View {
  @Environment(AppModel.self) var model
  let session: Session
  let connection: Connection?
  let focus: Int?

  var body: some View {
    let screen = session.makeScreen(model)
    VStack(spacing: 0) {
      Surface(screen: screen, focus: focus)
        .padding(.leading, 8).padding(.bottom, 4)
      if connection != nil {
        if let problem = session.problem {
          HStack {
            Text(problem).lineLimit(2)
            Button("Try Again") { session.retry(restart: session.status == "error") }
          }.padding(5)
        } else if session.status == "connecting" {
          ProgressView().controlSize(.small).padding(4)
        } else if session.status == "error" {
          HStack {
            Text("The shell couldn’t start.")
            Button("Restart") { session.retry(restart: true) }
          }.padding(5)
        }
      }
    }
    .task(id: Subscription(connection: connection.map(ObjectIdentifier.init), attempt: session.attempt)) {
      if let connection { await session.follow(connection, view: screen) }
    }
  }
}
