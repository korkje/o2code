import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The project's files.
struct FilesView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    if let server = model.server, let root = model.folder {
      let key = TreeStore.Key(server: server.id, root: root)
      TreeContent(store: .store(key), server: server).id(key)
    } else {
      ContentUnavailableView("No Files", systemImage: "folder", description: Text("Pick a thread or a project to see its files."))
    }
  }
}

/// The tree, as a tab of its own or beside an open file.
struct TreeContent: View {
  @Environment(AppModel.self) private var model
  let store: TreeStore
  let server: Server
  /// The file open beside the tree, which is marked and brought into view.
  var opened: String?
  @State private var checkout = ""
  @FocusState private var isFiltering: Bool

  private var activity: Int {
    model.openThread?.detail.entries.count { entry in
      switch entry.content {
      case .fileChange, .command, .checkpoint: !entry.isRunning
      default: false
      }
    } ?? 0
  }

  private struct Request: Hashable {
    var checkout: String
    var activity: Int
    var connection: ObjectIdentifier?
  }

  var body: some View {
    @Bindable var store = store
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        SearchField("Search Files", text: $store.filter, focus: $isFiltering)
          .onSubmit { if let path = store.selected { open(path, preview: false) } }
          .onKeyPress(.escape) {
            guard !store.filter.isEmpty else { return .ignored }
            store.filter = ""
            return .handled
          }
          .onKeyPress(.downArrow) { move(1) }
          .onKeyPress(.upArrow) { move(-1) }
        Menu {
          Button("Refresh") { Task { await store.refresh(server.connection) } }
          Button("Expand All") { Task { await store.expandAll(server.connection) } }
          Button("Collapse All") { store.collapseAll() }
          Divider()
          Button("Search in Contents…") { ContentSearch.shared.show() }
        } label: {
          Label("Tree Options", systemImage: "ellipsis").labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .help("Tree Options")
      }
      .padding(.horizontal, 10).padding(.vertical, 6)
      Divider()
      content.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .task(id: Request(checkout: checkout, activity: activity, connection: server.connection.map(ObjectIdentifier.init))) {
      await store.refresh(server.connection)
    }
    .task(id: opened) {
      // A file picked in the tree is already where it was; one opened from elsewhere is unfolded to.
      if let opened, store.selected != opened { await store.reveal(opened, server.connection) }
    }
    .task(id: server.connection.map(ObjectIdentifier.init)) {
      try? await server.connection?.stream(GitStatus.method, GitStatus.request(folder: store.key.root)) { events in
        for event in events where event["local"] != nil { checkout = event["local"]!.serialized() }
      }
    }
    // Files made in other apps show on coming back.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await store.refresh(server.connection) }
    }
    .task(id: store.filter) {
      if !store.filter.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
      if !Task.isCancelled { await store.search(server.connection) }
    }
  }

  @ViewBuilder private var content: some View {
    let rows = store.rows
    if let problem = store.problem, store.listed[""] == nil {
      ContentUnavailableView {
        Label("Couldn’t Load Files", systemImage: "exclamationmark.triangle")
      } description: {
        Text(problem)
      } actions: {
        Button("Try Again") { Task { await store.refresh(server.connection) } }
      }
    } else if store.listed[""] == nil, store.found == nil {
      if server.status == .online {
        ProgressView().controlSize(.small)
      } else {
        ContentUnavailableView("Not Connected", systemImage: "wifi.slash", description: Text("Files are listed when the connection is back."))
      }
    } else if rows.isEmpty {
      if store.found != nil {
        ContentUnavailableView.search(text: store.filter)
      } else {
        ContentUnavailableView("Empty Folder", systemImage: "folder")
      }
    } else {
      list(rows)
    }
  }

  private func list(_ rows: [TreeStore.Row]) -> some View {
    @Bindable var store = store
    return ScrollViewReader { proxy in
      List(selection: $store.selected) {
        ForEach(rows) { row in line(row).listRowSeparator(.hidden) }
        if store.isTruncated {
          Text("Not every file is listed. Search to find the rest.").font(.caption).foregroundStyle(.secondary)
        }
      }
      .listStyle(.inset)
      .scrollContentBackground(.hidden)
      .environment(\.defaultMinListRowHeight, 22)
      .contextMenu(forSelectionType: String.self) { paths in
        if let path = paths.first, let row = rows.first(where: { $0.path == path }) {
          FileActionMenu(actions: FileMenu.actions(path, root: store.key.root, isDirectory: row.isDirectory, model: model))
        }
      } primaryAction: { paths in
        if let path = paths.first, let row = rows.first(where: { $0.path == path }) { activate(row, preview: false) }
      }
      .onKeyPress(.rightArrow) { fold(rows, open: true) }
      .onKeyPress(.leftArrow) { fold(rows, open: false) }
      .onKeyPress(.return) {
        guard let row = rows.first(where: { $0.path == store.selected }) else { return .ignored }
        activate(row, preview: false)
        return .handled
      }
      .onChange(of: store.selected) { if let selected = store.selected { proxy.scrollTo(selected) } }
      // Opening a file draws the tree anew, so it goes back to where it was scrolled.
      .background(ScrollKeeper(store: store))
    }
  }

  private func line(_ row: TreeStore.Row) -> some View {
    HStack(spacing: 5) {
      Image(systemName: "chevron.right")
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(.secondary)
        .rotationEffect(.degrees(row.isOpen ? 90 : 0))
        .frame(width: 10)
        .opacity(row.isDirectory ? 1 : 0)
      Image(systemName: row.isDirectory ? "folder" : symbol(row.path))
        .foregroundStyle(row.isDirectory ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .frame(width: 16)
      Text(row.name).lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 0)
    }
    .padding(.leading, CGFloat(row.depth) * 14)
    .opacity(row.isIgnored ? 0.5 : 1)
    .contentShape(.rect)
    // One click glances and a second keeps, as in T3.
    .simultaneousGesture(TapGesture().onEnded { click(row) })
    .help(row.path)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(row.name), \(row.isDirectory ? row.isOpen ? "open folder" : "folder" : "file")\(row.isIgnored ? ", ignored" : "")")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { activate(row) }
    .accessibilityAction(named: "Keep Open") { activate(row, preview: false) }
    .draggable(FileMenu.absolute(row.path, in: store.key.root))
  }

  private func symbol(_ path: String) -> String {
    let type = (path as NSString).pathExtension.lowercased()
    if FileDocument.imageExtensions.contains(type) { return "photo" }
    if type == "pdf" { return "doc.richtext" }
    if FileDocument.filmExtensions.contains(type) { return "film" }
    if FileDocument.soundExtensions.contains(type) { return "waveform" }
    if Delimited.separator(path) != nil { return "tablecells" }
    if ["md", "markdown", "mdx", "txt"].contains(type) { return "doc.text" }
    return Syntax.Language.of(path: path) == nil ? "doc" : "curlybraces"
  }

  /// Opening a file draws the tree anew, so the second click of two is told apart by its time.
  func click(_ row: TreeStore.Row, at now: Date = .now) {
    let isSecond = store.lastClick.map { $0.path == row.path && now.timeIntervalSince($0.time) <= NSEvent.doubleClickInterval } ?? false
    store.lastClick = isSecond ? nil : (row.path, now)
    store.selected = row.path
    activate(row, preview: !isSecond)
  }

  private func activate(_ row: TreeStore.Row, preview: Bool = true) {
    if !row.isDirectory {
      open(row.path, preview: preview)
    } else if store.found == nil {
      store.toggle(row, server.connection)
    }
  }

  private func open(_ path: String, preview: Bool) { model.showFile(path, preview: preview) }

  private func fold(_ rows: [TreeStore.Row], open: Bool) -> KeyPress.Result {
    guard store.found == nil, let row = rows.first(where: { $0.path == store.selected }) else { return .ignored }
    if row.isDirectory, row.isOpen != open {
      store.toggle(row, server.connection)
    } else if !open, let parent = rows.last(where: { row.path.hasPrefix($0.path + "/") }) {
      store.selected = parent.path
    } else {
      return .ignored
    }
    return .handled
  }

  /// Arrows move through the matches without leaving the filter field.
  private func move(_ step: Int) -> KeyPress.Result {
    let files = store.rows.filter { !$0.isDirectory }
    guard !files.isEmpty else { return .ignored }
    let now = files.firstIndex { $0.path == store.selected } ?? (step > 0 ? -1 : files.count)
    store.selected = files[min(max(now + step, 0), files.count - 1)].path
    return .handled
  }
}

/// Saves how far the tree is scrolled and puts it back when the tree is drawn again.
private struct ScrollKeeper: NSViewRepresentable {
  let store: TreeStore

  final class Marker: NSView {
    var store: TreeStore?
    private var token: NSObjectProtocol?

    override func viewDidMoveToWindow() {
      if let token { NotificationCenter.default.removeObserver(token) }
      token = nil
      guard window != nil else { return }
      // A moment later, when the list has its rows.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.attach() }
    }

    /// The list's scroll view, which is the nearest one around the mark.
    private var scroll: NSScrollView? {
      var view = superview
      while let now = view {
        if let found = now.first(NSTableView.self)?.enclosingScrollView { return found }
        view = now.superview
      }
      return nil
    }

    private func attach() {
      guard let scroll, let store else { return }
      if let y = store.scrollY {
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
      }
      scroll.contentView.postsBoundsChangedNotifications = true
      token = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak scroll, weak store] _ in
        MainActor.assumeIsolated { if let scroll, scroll.window != nil { store?.scrollY = scroll.contentView.bounds.minY } }
      }
    }
  }

  func makeNSView(context: Context) -> Marker {
    let view = Marker()
    view.store = store
    return view
  }

  func updateNSView(_ view: Marker, context: Context) {}
}
