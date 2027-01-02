import O2Core
import SwiftUI
import T3Kit

struct RootView: View {
  @Environment(AppModel.self) private var model
  /// Below T3's own limit there is no room for both sides, so the panel lies over the thread.
  @State private var isNarrow = false
  /// The width the panel opens with: T3's 540, or less where the thread needs the room.
  @State private var panelWidth = 540.0
  @State private var columns = NavigationSplitViewVisibility.automatic
  /// The window became too small for the thread list, which comes back when there is room.
  @State private var hidList = false
  @State private var ahead = Ahead()
  /// Whether the panel beside the thread is out. The system loses a change that comes while it moves, so
  /// that one waits for the move to end.
  @State private var isOut: Bool?
  private var isBeside: Bool { model.showsInspector && !isNarrow && !model.panels.isMaximized }

  private func movePanel(from before: Bool) {
    guard ahead.width == nil, (isOut ?? before) != isBeside else { return }
    isOut = isBeside
    ahead.go(by: (ahead.panel ?? panelWidth) * (isBeside ? -1 : 1))
  }

  var body: some View {
    @Bindable var model = model
    Group {
      if model.servers.isEmpty {
        WelcomeView().navigationTitle("O2 Code")
      } else {
        NavigationSplitView(columnVisibility: $columns) {
          SidebarView(isHidden: columns == .detailOnly).navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 380)
        } detail: {
          DetailArea(isNarrow: isNarrow).overlay { if isNarrow { InspectorSheet() } }
        }
        .inspector(isPresented: .init(get: { isOut ?? isBeside }, set: { if !isNarrow, !model.panels.isMaximized, ahead.width == nil { (isOut, model.showsInspector) = ($0, $0) } })) {
          // Not kept alive behind the sheet, or two copies would share one terminal or web page.
          Group { if isNarrow || model.panels.isMaximized { Color.clear } else { InspectorView() } }
            .onGeometryChange(for: Double.self) { $0.size.width } action: { if $0 >= 360 { ahead.panel = $0 } }
            .inspectorColumnWidth(min: 360, ideal: panelWidth, max: 1400)
        }
      }
    }
    .environment(ahead)
    .onChange(of: isBeside) { before, _ in movePanel(from: before) }
    .onChange(of: ahead.width == nil) { if let isOut { movePanel(from: isOut) } }
    .frame(minWidth: 720, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
    // Of the window, since the columns claim to be wider while one of them slides in.
    .onGeometryChange(for: Bool.self) { $0.size.width <= 980 } action: { (isNarrow, model.hasRoomBeside) = ($0, !$0) }
    // T3's limit too.
    .onGeometryChange(for: Bool.self) { $0.size.width < 768 } action: { makeRoom($0) }
    .onGeometryChange(for: Double.self) { min(540, max(360, (($0.size.width - 700) / 30).rounded(.down) * 30)) } action: { panelWidth = $0 }
    .overlay { ForEach(Extensions.app.overlays.indices, id: \.self) { Extensions.app.overlays[$0]() } }
    .alert(model.closingPanel?.title ?? "", isPresented: .init(get: { model.closingPanel != nil }, set: { if !$0 { model.closingPanel = nil } }), presenting: model.closingPanel) { closing in
      Button("Close", role: .destructive) { model.close(closing.panel) }
      Button("Cancel", role: .cancel) {}
    } message: { Text($0.message) }
    .modifier(UpdateAnswer())
    .alert("Something Went Wrong", isPresented: .init(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
    } message: {
      Text(model.problem ?? "")
    }
  }

  private func makeRoom(_ isTight: Bool) {
    guard isTight || hidList else { return }
    hidList = isTight && columns != .detailOnly
    withAnimation(Motion.move) { columns = isTight ? .detailOnly : .all }
  }
}

private struct DetailArea: View {
  let isNarrow: Bool
  @Environment(AppModel.self) private var model
  @Environment(Ahead.self) private var ahead
  @State private var height = 600.0
  @State private var width = 800.0

  var body: some View {
    @Bindable var model = model
    VStack(spacing: 0) {
      if model.showsInspector, model.panels.isMaximized, !isNarrow {
        InspectorView().transition(.opacity)
      } else { switch model.destination {
      case .thread: if let thread = model.openThread { ThreadView(thread: thread) }
      case .newThread(let project, _): NewThreadView(project: project)
      case .settings: SettingsView().fadesIn().onExitCommand { model.leavePage() }
      case .page(let page):
        Group { if let view = Extensions.app.pages[page] { view() } else { NotBuiltYet(page.title, symbol: page.symbol) } }
          .fadesIn().id(page)
          .onExitCommand { model.leavePage() }
      case nil:
        StartView()
      } }
      if !isPage {
        BottomDrawer(isOpen: model.showsTerminal, of: model.selectedThread?.ref) {
          VStack(spacing: 0) {
            Divider()
            if let terminal = Extensions.app.terminal { terminal() } else { NotBuiltYet("Terminal", symbol: "terminal").frame(height: 240) }
          }
        }
      }
    }
    .background(Color(nsColor: .textBackgroundColor))
    .onGeometryChange(for: Bool.self) { Column.reserve(for: $0.size.width, showsDetails: true) > 0 } action: { if ahead.width == nil { model.fitsDetails = $0 } }
    .onChange(of: ahead.width) { model.fitsDetails = Column.reserve(for: ahead.width ?? ahead.now, showsDetails: true) > 0 }
    .onGeometryChange(for: Double.self) { $0.size.width } action: { ahead.now = $0 }
    .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
    .onGeometryChange(for: Double.self) { ($0.size.width / 20).rounded() * 20 } action: { width = $0 }
    .onChange(of: model.destination) { model.dropsDetails = false }
    .navigationTitle(title)
    .navigationSubtitle(subtitle)
    .toolbar(removing: hasTitleMenu ? .title : nil)
    .toolbar {
      ToolbarItemGroup(placement: .navigation) {
        Button("Back", systemImage: "chevron.left") { model.goBack() }.disabled(!model.canGoBack).help("Back")
        Button("Forward", systemImage: "chevron.right") { model.goForward() }.disabled(!model.canGoForward).help("Forward")
      }
      if case .thread = model.destination, let thread = model.selectedThread {
        ToolbarItem(placement: .navigation) { ThreadTitle(thread: thread).frame(maxWidth: max(120, width - 330), alignment: .leading) }
          .sharedBackgroundVisibility(.hidden)
      }
      // Where the window draws no title, nothing else keeps the buttons on the right.
      if hasTitleMenu { ToolbarSpacer(.flexible) }
      // Pages lie in front of the thread. The arrows go through them one at a time, and this leads out.
      if isPage {
        ToolbarItem(placement: .primaryAction) { Button { model.leavePage() } label: { Text("Done").padding(.horizontal, 6) }.help("Back to the thread (Esc)") }
        ToolbarSpacer(.fixed, placement: .primaryAction)
      }
      ToolbarItemGroup(placement: .primaryAction) {
        if !isPage {
          Toggle("Details", systemImage: "list.bullet.rectangle", isOn: $model.detailsAreOpen).help("Show or hide details")
            .popover(isPresented: $model.dropsDetails, arrowEdge: .bottom) {
              if let thread = model.selectedThread { DetailsCard(thread: thread, maxHeight: height - 24, isDropped: true).frame(width: Column.card) }
            }
          Toggle("Terminal", systemImage: "rectangle.bottomthird.inset.filled", isOn: $model.showsTerminal).help("Show or hide the terminal")
        }
        Toggle("Inspector", systemImage: "sidebar.right", isOn: $model.showsInspector).help("Show or hide the inspector")
      }
    }
  }

  private var hasTitleMenu: Bool { if case .thread = model.destination { model.selectedThread != nil } else { false } }

  /// Pages have no details and no terminal of their own.
  private var isPage: Bool { model.destination?.isPage == true }

  private var title: String {
    switch model.destination {
    case .thread: model.selectedThread?.title ?? "Thread"
    case .newThread: "New Thread"
    case .settings: SettingsView.pane(model)?.title ?? "Settings"
    case .page(let page): page.title
    case nil: ""
    }
  }

  private var subtitle: String {
    switch model.destination {
    case .thread: model.project(model.selectedThread?.projectRef)?.title ?? ""
    case .newThread(let project, _): model.project(project)?.title ?? ""
    case .settings: SettingsView.pane(model) == nil ? "" : "Settings"
    default: ""
    }
  }
}

/// With nothing open yet, a new thread in the project used last is, as in T3. Without projects there is
/// one to add first.
private struct StartView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    let isLoaded = model.servers.contains(where: \.shell.isLoaded)
    let latest = model.projects.first { !$0.isScratch }?.ref
    VStack(spacing: 14) {
      if isLoaded, latest == nil {
        Text("What should we work on?").font(.largeTitle.weight(.semibold))
        HStack {
          Button("Add Project…") { model.startAddingProject() }.buttonStyle(.glassProminent).disabled(!model.canAddProject)
          if let start = Extensions.app.commands.first(where: { $0.id == "chat.newWithoutProject" }) { Button("Start Without a Project") { start.run(model) } }
        }
        .controlSize(.large)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onChange(of: latest, initial: true) { if isLoaded, let latest, model.destination == nil { model.newThread(in: latest) } }
  }
}

/// The panel on the right in a narrow window. A click beside it or Escape closes it.
private struct InspectorSheet: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    GeometryReader { area in
      ZStack(alignment: .trailing) {
        if model.showsInspector {
          Color.black.opacity(0.15).ignoresSafeArea().contentShape(.rect)
            .onTapGesture { model.showsInspector = false }.accessibilityHidden(true).transition(.opacity)
          InspectorView(canMaximize: false)
            .frame(width: min(540, area.size.width - 40)).frame(maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 16))
            .clipShape(.rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.separator) }
            .shadow(color: .black.opacity(0.2), radius: 18, y: 4).padding(8)
            .onExitCommand { model.showsInspector = false }
            .transition(Motion.slide(from: .trailing))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
      .animation(Motion.move, value: model.showsInspector)
    }
  }
}
