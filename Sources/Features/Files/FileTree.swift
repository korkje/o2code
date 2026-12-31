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

private struct TreeContent: View {
  @Environment(AppModel.self) private var model
  let store: TreeStore
  let server: Server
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
        TextField("Search files", text: $store.filter)
          .textFieldStyle(.roundedBorder)
          .focused($isFiltering)
          .onSubmit { if let path = store.selected { open(path) } }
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
          Label("Tree Options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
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
        if let path = paths.first, let row = rows.first(where: { $0.path == path }) { activate(row) }
      }
      .onKeyPress(.rightArrow) { fold(rows, open: true) }
      .onKeyPress(.leftArrow) { fold(rows, open: false) }
      .onKeyPress(.return) {
        guard let row = rows.first(where: { $0.path == store.selected }) else { return .ignored }
        activate(row)
        return .handled
      }
      .onChange(of: store.selected) { if let selected = store.selected { proxy.scrollTo(selected) } }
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
    // One click opens, as in T3.
    .simultaneousGesture(TapGesture().onEnded {
      store.selected = row.path
      activate(row)
    })
    .help(row.path)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(row.name), \(row.isDirectory ? row.isOpen ? "open folder" : "folder" : "file")\(row.isIgnored ? ", ignored" : "")")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { activate(row) }
    .draggable(FileMenu.absolute(row.path, in: store.key.root))
  }

  private func symbol(_ path: String) -> String {
    let type = (path as NSString).pathExtension.lowercased()
    if FileDocument.imageExtensions.contains(type) { return "photo" }
    if type == "pdf" { return "doc.richtext" }
    if ["md", "markdown", "mdx", "txt"].contains(type) { return "doc.text" }
    return Syntax.Language.of(path: path) == nil ? "doc" : "curlybraces"
  }

  private func activate(_ row: TreeStore.Row) {
    if !row.isDirectory {
      open(row.path)
    } else if store.found == nil {
      store.toggle(row, server.connection)
    }
  }

  private func open(_ path: String) { model.showFile(path) }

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
