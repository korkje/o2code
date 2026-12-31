import O2Core
import SwiftUI
import T3Kit

struct RootView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var model = model
    Group {
      if model.servers.isEmpty {
        WelcomeView().navigationTitle("O2 Code")
      } else {
        NavigationSplitView {
          SidebarView().navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 380)
        } detail: {
          DetailArea()
        }
        .inspector(isPresented: $model.showsInspector) {
          InspectorView().inspectorColumnWidth(min: 280, ideal: 380, max: 720)
        }
      }
    }
    .frame(minWidth: 720, minHeight: 480)
    .overlay { ForEach(Extensions.app.overlays.indices, id: \.self) { Extensions.app.overlays[$0]() } }
    .alert("Something Went Wrong", isPresented: .init(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
    } message: {
      Text(model.problem ?? "")
    }
  }
}

private struct DetailArea: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var model = model
    VStack(spacing: 0) {
      switch model.destination {
      case .thread: if let thread = model.openThread { ThreadView(thread: thread).id(thread.id) }
      case .newThread(let project): NewThreadView(project: project)
      case .settings: SettingsView()
      case .page(let page): if let view = Extensions.app.pages[page] { view() } else { NotBuiltYet(page.title, symbol: page.symbol) }
      case nil:
        ContentUnavailableView("No Thread Selected", systemImage: "bubble.left.and.bubble.right")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      if model.showsTerminal {
        Divider()
        if let terminal = Extensions.app.terminal { terminal() } else { NotBuiltYet("Terminal", symbol: "terminal").frame(height: 240) }
      }
    }
    .background(Color(nsColor: .textBackgroundColor))
    .navigationTitle(title)
    .navigationSubtitle(subtitle)
    .toolbar {
      ToolbarItemGroup(placement: .primaryAction) {
        Toggle("Details", systemImage: "list.bullet.rectangle", isOn: $model.showsDetails).help("Show or hide details")
        Toggle("Terminal", systemImage: "rectangle.bottomthird.inset.filled", isOn: $model.showsTerminal).help("Show or hide the terminal")
        Toggle("Inspector", systemImage: "sidebar.right", isOn: $model.showsInspector).help("Show or hide the inspector")
      }
    }
  }

  private var title: String {
    switch model.destination {
    case .thread: model.selectedThread?.title ?? "Thread"
    case .newThread: "New Thread"
    case .settings: "Settings"
    case .page(let page): page.title
    case nil: "O2 Code"
    }
  }

  private var subtitle: String {
    switch model.destination {
    case .thread: model.project(model.selectedThread?.projectRef)?.title ?? ""
    case .newThread(let project): model.project(project)?.title ?? ""
    default: ""
    }
  }
}
