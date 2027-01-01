import O2Core
import SwiftUI
import T3Kit
import UniformTypeIdentifiers

struct SidebarView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.accessibilityReduceMotion) private var reducesMotion
  @State private var heights = RowHeights()
  /// The first threads to arrive are simply there. Later changes move.
  @State private var isFilled = false

  var body: some View {
    @Bindable var model = model
    // Once a minute is enough: it moves "4m" along and wakes snoozed threads.
    TimelineView(.periodic(from: .now, by: 60)) { context in
      list(model.shelves(now: context.date), now: context.date)
    }
    .searchable(text: search, placement: .sidebar, prompt: "Search")
    .task(id: model.servers.contains { $0.shell.isLoaded }) {
      guard model.servers.contains(where: \.shell.isLoaded) else { return }
      try? await Task.sleep(for: .seconds(0.5))
      isFilled = true
    }
    .safeAreaBar(edge: .bottom, spacing: 0) { footer }
    .toolbar {
      ToolbarItemGroup {
        Menu("Filter", systemImage: model.projectFilter == nil && model.serverFilter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") {
          if model.servers.count > 1 {
            Picker("Machine", selection: $model.serverFilter) {
              Text("All Machines").tag(Server.ID?.none)
              ForEach(model.servers) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.inline)
          }
          Picker("Project", selection: $model.projectFilter) {
            Text("All Projects").tag(Ref?.none)
            ForEach(projects, id: \.ref) { Text(label($0)).tag(Optional($0.ref)) }
          }
          .pickerStyle(.inline)
          Divider()
          Button("Add Project…", systemImage: "folder.badge.plus") { model.isAddingProject = true }.disabled(model.localServer == nil)
        }
        .menuIndicator(.hidden)
        .help("Filter")
        Button("New Thread", systemImage: "square.and.pencil") { model.askForNewThread(here: NSEvent.modifierFlags.contains(.shift)) }.help("New thread. With ⇧ in the project that is open")
      }
    }
    .modifier(ThreadQuestions())
    .fileImporter(isPresented: $model.isAddingProject, allowedContentTypes: [.folder]) { result in
      if case .success(let url) = result { Task { await model.addProject(at: url) } }
    }
  }

  /// Results follow the typing at once.
  private var search: Binding<String> {
    Binding(get: { model.search }, set: { text in withoutAnimation { model.search = text } })
  }

  private var projects: [Project] {
    model.projects.filter { model.serverFilter == nil || $0.serverId == model.serverFilter }
  }

  /// Two machines often have the same project, so the machine is named when there are several.
  private func label(_ project: Project) -> String {
    guard model.servers.count > 1, model.serverFilter == nil, let server = model.server(project.serverId) else { return project.title }
    return "\(project.title) – \(server.name)"
  }

  /// One row of the list. It is a single run of rows, headers included, because a list takes no
  /// drop after the last row of a run that something else follows.
  fileprivate enum Row: Identifiable {
    case header(ThreadSummary.Shelf)
    case thread(ThreadSummary, ThreadSummary.Shelf, Place = .list)
    case group(ThreadGroup, [ThreadSummary])
    case folder(ProjectFolder)
    /// Shows all of a folder, or its first few again.
    case rest(ProjectFolder)
    case gap
    case more(Int)

    enum Place: Equatable { case list, folder, group(ThreadGroup) }

    enum ID: Hashable {
      /// A thread that starts or finishes a run can cross the whole list. It counts as another row
      /// then, which fades from one place to the other, as in T3.
      case header(ThreadSummary.Shelf), thread(Ref, isWorking: Bool), group(String), folder(String), rest(String), gap, more
    }

    var id: ID {
      switch self {
      case .header(let shelf): .header(shelf)
      case .thread(let thread, let shelf, _): .thread(thread.ref, isWorking: shelf == .working)
      case .group(let group, _): .group(group.id)
      case .folder(let folder): .folder(folder.id)
      case .rest(let folder): .rest(folder.id)
      case .gap: .gap
      case .more: .more
      }
    }

    /// Rows of one kind are equally high.
    var kind: String {
      switch self {
      case .header: "header"
      case .thread(let thread, let shelf, let place): "thread \(thread.branch != nil) \(place == .folder || shelf.isQuiet)"
      case .group, .folder: "fold"
      case .rest, .gap, .more: "\(id)"
      }
    }
  }

  private func rows(_ shelves: ThreadShelves) -> [Row] {
    // Places to drop a thread appear while one is dragged.
    let isDragging = model.dragged != nil
    func threads(_ threads: [ThreadSummary], _ shelf: ThreadSummary.Shelf) -> [Row] { threads.map { .thread($0, shelf) } }

    func grouped(_ shelf: ThreadSummary.Shelf) -> [Row] {
      model.parts(of: shelf, in: shelves).flatMap { part -> [Row] in
        switch part {
        case .thread(let thread): return [.thread(thread, shelf)]
        case .group(let group, let members): return [.group(group, members)] + model.rows(of: group, members).map { .thread($0, shelf, .group(group)) }
        }
      }
    }

    var rows: [Row] = []
    let hasPinned = !shelves.pinned.isEmpty || isDragging
    if hasPinned { rows += [.header(.pinned)] + grouped(.pinned) + [.header(.active)] }
    if Choices.shared.groupsByProject {
      for folder in model.folders(shelves) {
        rows += [.folder(folder)] + model.rows(of: folder).map { .thread($0, .active, .folder) }
        if folder.threads.count > ProjectFolder.preview, model.isOpen(folder), model.search.isEmpty { rows.append(.rest(folder)) }
      }
    } else {
      rows += grouped(.active)
    }
    let bottom = [ThreadSummary.Shelf.working, .snoozed, .settled].filter { !shelves[$0].isEmpty || ($0 == .settled && isDragging) }
    if !bottom.isEmpty { rows.append(.gap) }
    for shelf in bottom { rows += [.header(shelf)] + threads(model.rows(of: shelf, in: shelves), shelf) }
    let hidden = shelves.settled.count - model.settledLimit
    if hidden > 0, model.openShelves.contains(.settled), model.search.isEmpty { rows.append(.more(min(25, hidden))) }
    return rows
  }

  private func drop(at index: Int, in rows: [Row]) {
    if let drag = model.draggedGroup {
      let place = place(at: index, in: rows, forGroup: true)
      if place.shelf == drag.shelf { model.drop(drag.group, on: place.shelf, at: place.index) }
      return
    }
    guard let dragged = model.dragged else { return }
    // Between the heading of a group and its last thread is inside it.
    if case .thread(_, _, .group(let group))? = rows[safe: index] { return model.setGroup([dragged], to: group) }
    let place = place(at: index, in: rows, forGroup: false)
    model.drop(dragged, on: place.shelf, at: place.index)
  }

  /// The shelf there, and how many threads and groups stand above. Active groups come before all
  /// active threads, so there each kind counts its own.
  private func place(at index: Int, in rows: [Row], forGroup: Bool) -> (shelf: ThreadSummary.Shelf, index: Int) {
    var place = (shelf: ThreadSummary.Shelf.active, index: 0)
    for row in rows.prefix(index) {
      switch row {
      case .header(let shelf): place = (shelf, 0)
      case .thread(_, _, .list): if place.shelf != .active || !forGroup { place.index += 1 }
      case .group: if place.shelf != .active || forGroup { place.index += 1 }
      case .thread, .gap, .more, .folder, .rest: break
      }
    }
    return place
  }

  private func list(_ shelves: ThreadShelves, now: Date) -> some View {
    let rows = rows(shelves)
    return List(selection: selection) {
      ForEach(rows) { row in
        switch row {
        case .header(let shelf): header(shelf, shelves)
        case .thread(let thread, let shelf, let place): self.row(thread, on: shelf, place, now)
        case .group(let group, let members): GroupHeader(group: group, members: members).itemProvider { drag(group, members) }
        case .folder(let folder): FolderHeader(folder: folder)
        case .rest(let folder):
          Button(model.fullFolders.contains(folder.id) ? "Show Less" : "Show \(folder.threads.count - ProjectFolder.preview) More") { model.toggleAll(of: folder) }
            .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).padding(.leading, 21).padding(.vertical, 4)
            .selectionDisabled()
        case .gap: ShelfGap(rows: rows, heights: heights)
        case .more(let count):
          Button("Show \(count) More") { model.settledLimit += 25 }
            .buttonStyle(.plain).foregroundStyle(.secondary).padding(.vertical, 6)
            .selectionDisabled()
        }
      }
      .onInsert(of: [.sidebarThread, .sidebarGroup]) { index, _ in drop(at: index, in: rows) }
    }
    // A drag moves the rows itself.
    .animation(isFilled && !reducesMotion && model.dragged == nil && model.draggedGroup == nil ? .easeOut(duration: 0.15) : nil, value: rows.map(\.id))
    .environment(\.defaultMinListRowHeight, 1)
    .contextMenu(forSelectionType: Ref.self) { refs in
      if !refs.isEmpty { ThreadMenu(refs: model.visibleOrder.map(\.ref).filter(refs.contains)) }
    } primaryAction: { refs in
      if refs.count == 1 { model.renaming = refs.first }
    }
    .overlay {
      if model.servers.contains(where: \.shell.isLoaded), shelves == ThreadShelves([], now: now) {
        if model.search.isEmpty { Text("No threads").foregroundStyle(.secondary) } else { ContentUnavailableView.search(text: model.search) }
      }
    }
  }

  private func drag(_ group: ThreadGroup, _ members: [ThreadSummary]) -> NSItemProvider? {
    guard model.search.isEmpty, let first = members.first else { return nil }
    model.dragStarted(group, on: model.shelves(now: .now).pinned.contains { $0.ref == first.ref } ? .pinned : .active)
    return .inApp(.sidebarGroup)
  }

  @ViewBuilder private func header(_ shelf: ThreadSummary.Shelf, _ shelves: ThreadShelves) -> some View {
    switch shelf {
    case .pinned: ShelfHeader(title: "Pinned").modifier(DropTarget(shelf: shelf))
    case .active: ShelfHeader(title: Choices.shared.groupsByProject ? "Projects" : "Threads").modifier(DropTarget(shelf: shelf))
    case .working, .snoozed, .settled:
      let header = ShelfHeader(
        title: shelf.rawValue.capitalized, count: shelves[shelf].count,
        isOpen: model.openShelves.contains(shelf) || !model.search.isEmpty
      ) { toggle(shelf, among: shelves) }
      if shelf == .settled { header.modifier(DropTarget(shelf: shelf)) } else { header }
    }
  }

  /// Below a gap the header moves too, and the table does not animate that. The list then fades over
  /// to its new look. Without a gap the rows slide out from under the header as usual.
  private func toggle(_ shelf: ThreadSummary.Shelf, among shelves: ThreadShelves) {
    guard heights.gap(in: rows(shelves)) > 1 else { return model.toggle(shelf) }
    if !reducesMotion { heights.fade() }
    withoutAnimation { model.toggle(shelf) }
  }

  private func withoutAnimation(_ change: () -> Void) {
    var now = Transaction()
    now.disablesAnimations = true
    withTransaction(now, change)
  }

  /// The open thread is the selected row. With ⌘ or ⇧ several can be picked, and the open one stays open.
  private var selection: Binding<Set<Ref>> {
    Binding(
      get: {
        if !model.picked.isEmpty { return model.picked }
        return if case .thread(let ref) = model.destination { [ref] } else { [] }
      },
      set: { refs in
        model.picked = refs.count > 1 ? refs : []
        if refs.count == 1, let ref = refs.first { model.destination = .thread(ref) }
      })
  }

  private func row(_ thread: ThreadSummary, on shelf: ThreadSummary.Shelf, _ place: Row.Place, _ now: Date) -> some View {
    let server = model.server(thread.serverId)
    let project = server?.project(thread.projectId)
    return ThreadRow(
      thread: thread, shelf: shelf, project: project, picture: model.picture(of: project), agent: server?.agent(thread.model?.agentId),
      machine: model.servers.count > 1 && server?.isThisMac != true ? server?.name : nil, now: now, isInFolder: place == .folder)
      .padding(.leading, place == .list || place == .folder ? 0 : 14)
      .background(CalmSelection())
      .modifier(FileTarget(thread: thread.ref))
      .itemProvider {
        // A busy thread has no place of its own to move, and search results have no order.
        guard shelf != .working, model.search.isEmpty, model.renaming == nil else { return nil }
        model.dragStarted(thread.ref)
        return .inApp(.sidebarThread)
      }
      .tag(thread.ref)
  }

  /// Opens a page. The one that is open is marked, and leads back to the thread.
  private func pageButton(_ page: Destination, _ title: String, @ViewBuilder icon: () -> some View) -> some View {
    let isOpen = model.destination == page
    return Button { model.toggle(page: page) } label: { Label { Text(title) } icon: { icon() } }
      .background(.primary.opacity(isOpen ? 0.12 : 0), in: .capsule)
      .help(title).accessibilityAddTraits(isOpen ? .isSelected : [])
  }

  private var footer: some View {
    VStack(spacing: 0) {
      ForEach(model.servers) { server in
        if case .offline(let reason) = server.status {
          Label(model.servers.count > 1 ? "Reconnecting to \(server.name)…" : "Reconnecting…", systemImage: "wifi.exclamationmark")
            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 6).help(reason)
        }
      }
      UpdateNotice()
      HStack(spacing: 10) {
        if model.destination?.isPage == true {
          // Leads back to the thread, in the place where T3 has it.
          Button("Back", systemImage: "chevron.left") { model.leavePage() }
            .buttonStyle(BarButtonStyle()).labelStyle(.iconOnly).glassEffect(.regular, in: .capsule)
            .help("Back to the thread (Esc)")
        }
        HStack(spacing: 0) {
          pageButton(.settings, "Settings") { Image(systemName: "gearshape") }
          pageButton(.page(.pullRequests), Page.pullRequests.title) { PullRequestIcon() }
          if model.servers.contains(where: { $0.capabilities["issues"]?.bool == true }) {
            pageButton(.page(.issues), Page.issues.title) { Image(systemName: Page.issues.symbol) }
          }
          pageButton(.page(.usage), Page.usage.title) { Image(systemName: Page.usage.symbol) }
        }
        .buttonStyle(BarButtonStyle()).labelStyle(.iconOnly)
        .glassEffect(.regular, in: .capsule)
        if let notice = model.undoNotice {
          Button { model.undo() } label: {
            HStack(spacing: 4) {
              Text(notice.summary).foregroundStyle(.secondary)
              Text("Undo").foregroundStyle(.tint)
            }
            .lineLimit(1).contentShape(.rect)
          }
          .buttonStyle(.plain).font(.callout).help("Undo (⌘Z)").transition(.opacity)
        }
        Spacer(minLength: 0)
      }
      .animation(.easeOut(duration: 0.2), value: model.undoNotice?.summary)
      .padding(10)
    }
  }
}

/// Looks like the buttons in the window's toolbar, which share one piece of glass.
private struct BarButtonStyle: ButtonStyle {
  @Environment(\.appearsActive) private var isActive
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 15))
      .foregroundStyle(isActive ? .primary : .tertiary)
      .frame(width: 38, height: 36)
      .background(.primary.opacity(configuration.isPressed ? 0.14 : isHovered ? 0.07 : 0), in: .capsule)
      .contentShape(.capsule)
      .onHover { isHovered = $0 }
  }
}

extension UTType {
  /// A thread on its way to another place in the sidebar.
  static let sidebarThread = UTType(exportedAs: "no.okal.o2code.thread")
  /// The same for a group.
  static let sidebarGroup = UTType(exportedAs: "no.okal.o2code.group")
}

extension NSItemProvider {
  /// Tells only what kind of thing is dragged. The model knows which one.
  fileprivate static func inApp(_ type: UTType) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.registerDataRepresentation(for: type, visibility: .ownProcess) { done in
      done(Data(), nil)
      return nil
    }
    return provider
  }
}

/// Lets a thread be dropped on the header of a shelf, which works for empty and folded ones too.
/// A list ignores SwiftUI's own drop areas on its rows, so this is an AppKit view behind the header.
private struct DropTarget: ViewModifier {
  @Environment(AppModel.self) private var model
  @State private var isTargeted = false
  let shelf: ThreadSummary.Shelf

  func body(content: Content) -> some View {
    content
      .background(.tint.opacity(isTargeted ? 0.25 : 0), in: .rect(cornerRadius: 6))
      .background(DropArea(type: .init(UTType.sidebarThread.identifier), isTargeted: $isTargeted) { _ in
        if let dragged = model.dragged { model.drop(dragged, on: shelf, at: 0) }
      })
  }
}

/// Lets files be dropped on a thread, which opens it with them in its message box.
private struct FileTarget: ViewModifier {
  @Environment(AppModel.self) private var model
  @State private var isTargeted = false
  let thread: Ref

  func body(content: Content) -> some View {
    content
      .background(.tint.opacity(isTargeted ? 0.25 : 0), in: .rect(cornerRadius: 6))
      .background(DropArea(type: .fileURL, isTargeted: $isTargeted) { board in
        let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        model.destination = .thread(thread)
        for file in files { Extensions.app.attachFile?(file, model) }
      })
  }
}

struct DropArea: NSViewRepresentable {
  let type: NSPasteboard.PasteboardType
  @Binding var isTargeted: Bool
  let drop: (NSPasteboard) -> Void

  func makeNSView(context: Context) -> AreaView {
    let view = AreaView()
    view.registerForDraggedTypes([type])
    return view
  }

  func updateNSView(_ view: AreaView, context: Context) {
    view.target = { isTargeted = $0 }
    view.drop = drop
  }

  final class AreaView: NSView {
  var target: (Bool) -> Void = { _ in }
  var drop: (NSPasteboard) -> Void = { _ in }

  override func draggingEntered(_ drag: any NSDraggingInfo) -> NSDragOperation {
    target(true)
    return draggingUpdated(drag)
  }

  override func draggingUpdated(_ drag: any NSDraggingInfo) -> NSDragOperation {
    drag.draggingSourceOperationMask.contains(.move) ? .move : .copy
  }

  override func draggingExited(_ drag: (any NSDraggingInfo)?) { target(false) }

  override func performDragOperation(_ drag: any NSDraggingInfo) -> Bool {
    target(false)
    drop(drag.draggingPasteboard)
    return true
  }
  }
}

/// Names a shelf. Those at the bottom of the list also fold.
private struct ShelfHeader: View {
  let title: String
  var count: Int?
  var isOpen = true
  var toggle: (() -> Void)?

  var body: some View {
    if let toggle {
      Button(action: toggle) { label }
        .buttonStyle(.plain)
        .selectionDisabled()
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    } else {
      label.selectionDisabled().accessibilityAddTraits(.isHeader)
    }
  }

  private var label: some View {
    HStack(spacing: 8) {
      Text(title)
      Rectangle().fill(.separator).frame(height: 1)
      if let count { Text(count, format: .number).monospacedDigit().fontWeight(.regular) }
      if toggle != nil { Image(systemName: "chevron.right").imageScale(.small).rotationEffect(.degrees(isOpen ? 90 : 0)) }
    }
    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
    .frame(height: 28)
    .contentShape(.rect)
  }
}

/// The heading of a folder or a group, which opens and closes it. Closed, it tells how many threads
/// there are and whether one needs attention.
private struct FoldHeader<Icon: View, Actions: View>: View {
  @State private var isHovered = false
  let title: String
  var note: String?
  let threads: [ThreadSummary]
  let shown: [ThreadSummary]
  let isOpen: Bool
  let toggle: () -> Void
  @ViewBuilder let icon: Icon
  /// Beside the title while the pointer is there.
  @ViewBuilder let actions: Actions

  var body: some View {
    let seen = Set(shown.map(\.ref))
    HStack(spacing: 5) {
      Button(action: toggle) {
        HStack(spacing: 5) {
          icon
          Text(title).fontWeight(.medium).lineLimit(1).layoutPriority(1)
          if let note { Text(note).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
          if let dot = ProjectFolder.dot(for: threads.filter { !seen.contains($0.ref) }) {
            Circle().fill(dot.color).frame(width: 6, height: 6).accessibilityLabel(dot.label)
          }
          Spacer(minLength: 4)
          if !isOpen, !threads.isEmpty { Text(threads.count, format: .number).monospacedDigit().font(.subheadline).foregroundStyle(.secondary) }
          Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0))
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain).accessibilityValue(isOpen ? "Expanded" : "Collapsed")
      if isHovered { actions.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary) }
    }
    .frame(height: 28).contentShape(.rect)
    .onHover { isHovered = $0 }
    .selectionDisabled()
  }
}

private struct FolderHeader: View {
  @Environment(AppModel.self) private var model
  @State private var isTargeted = false
  let folder: ProjectFolder

  var body: some View {
    FoldHeader(
      title: folder.project?.title ?? "Unknown project", note: machine, threads: folder.threads, shown: model.rows(of: folder),
      isOpen: model.isOpen(folder), toggle: { model.toggle(folder) }
    ) {
      ProjectBadge(picture: model.picture(of: folder.project))
    } actions: {
      if let project = folder.project { newThread(project).help("New thread in \(project.title)") }
    }
    .background(.tint.opacity(isTargeted ? 0.25 : 0), in: .rect(cornerRadius: 6))
    .background(DropArea(type: .init(UTType.sidebarThread.identifier), isTargeted: $isTargeted) { _ in take(model.dragged) })
    .contextMenu {
      if let project = folder.project {
        newThread(project)
        Button("Copy Path", systemImage: "document.on.document") { model.copy(project.path) }
      }
    }
  }

  /// Named when everything in it is on one other machine.
  private var machine: String? {
    guard model.servers.count > 1, let id = folder.project?.serverId, folder.threads.allSatisfy({ $0.serverId == id }),
      let server = model.server(id), !server.isThisMac else { return nil }
    return server.name
  }

  /// A thread dropped here is asked about before it changes project. A folder can hold clones on several machines.
  private func take(_ ref: Ref?) {
    guard let ref, model.canRelocate(ref), let thread = model.thread(ref), let project = folder.project,
      let there = model.projectsToMove(ref).first(where: {
        $0.id != thread.projectId && ($0.ref == project.ref || $0.repository != nil && $0.repository == project.repository)
      })
    else { return }
    model.relocation = Relocation(ref, to: .project(there.id))
  }

  private func newThread(_ project: Project) -> some View {
    Button("New Thread", systemImage: "square.and.pencil") { model.newThread(in: project.ref) }
  }
}

private struct GroupHeader: View {
  @Environment(AppModel.self) private var model
  @State private var isTargeted = false
  let group: ThreadGroup
  let members: [ThreadSummary]

  var body: some View {
    let refs = members.map(\.ref)
    FoldHeader(
      title: group.name, threads: members, shown: model.rows(of: group, members), isOpen: model.isOpen(group), toggle: { model.toggle(group) }
    ) {
      if let icon = group.icon { ProjectBadge(picture: .icon(icon)) } else { Image(systemName: "square.stack").imageScale(.small).foregroundStyle(.secondary).frame(width: 16) }
    } actions: {
      newThread.help("New thread in \(group.name)")
    }
    .background(.tint.opacity(isTargeted ? 0.25 : 0), in: .rect(cornerRadius: 6))
    .background(DropArea(type: .init(UTType.sidebarThread.identifier), isTargeted: $isTargeted) { _ in
      if let dragged = model.dragged { model.setGroup([dragged], to: group) }
    })
    .contextMenu {
      newThread
      Button("Edit Group…", systemImage: "pencil") { model.editingGroup = group }
      Divider()
      let pinned = refs.filter { model.threads([$0]).first?.pinnedAt != nil }
      if pinned.isEmpty {
        Button("Pin Group", systemImage: "pin") { model.togglePin(refs) }
      } else {
        Button("Unpin Group", systemImage: "pin.slash") { model.togglePin(pinned) }
      }
      Menu("Snooze Group", systemImage: "clock") { SnoozeItems(refs: refs) }.disabled(!members.allSatisfy(\.canSnooze))
      Button("Settle Group", systemImage: "checkmark.circle") { model.settle(refs) }
      Divider()
      Button("Ungroup", systemImage: "square.stack.3d.up.slash") { model.ungroup(group) }
    }
  }
}

extension GroupHeader {
  /// A group in several projects asks which one.
  @ViewBuilder fileprivate var newThread: some View {
    let projects = model.projects(of: group)
    if projects.count > 1 {
      let spansMachines = Set(projects.map(\.serverId)).count > 1
      Menu("New Thread", systemImage: "square.and.pencil") {
        ForEach(projects, id: \.ref) { project in
          Button(spansMachines ? "\(project.title) on \(model.server(project.serverId)?.name ?? "")" : project.title) {
            model.newThread(in: project.ref, group: group)
          }
        }
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    } else if let project = projects.first {
      Button("New Thread", systemImage: "square.and.pencil") { model.newThread(in: project.ref, group: group) }
    }
  }
}

extension ProjectFolder.Dot {
  fileprivate var color: Color {
    switch self {
    case .attention: .orange
    case .failed: .red
    case .working: .accentColor
    case .unread: .green
    }
  }

  fileprivate var label: String {
    switch self {
    case .attention: "Needs you"
    case .failed: "Failed"
    case .working: "Working"
    case .unread: "Done"
    }
  }
}

/// The empty row that pushes the shelves to the bottom while the list is shorter than the window.
/// In a longer list it has no height, and the shelves follow the threads.
///
/// Its height is worked out from the rows, so that it changes in the same step as they do. Measured
/// afterwards, the shelves would jump and then move back.
private struct ShelfGap: View {
  let rows: [SidebarView.Row]
  let heights: RowHeights

  var body: some View {
    Probe(rows: rows, heights: heights)
      .frame(height: heights.gap(in: rows))
      .listRowInsets(EdgeInsets())
      .selectionDisabled()
      .accessibilityHidden(true)
  }

  private struct Probe: NSViewRepresentable {
    let rows: [SidebarView.Row]
    let heights: RowHeights

    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) {
      view.report = { heights.note($0, of: rows) }
      view.measureSoon()
    }
  }

  final class ProbeView: NSView {
    var report: (NSTableView) -> Void = { _ in }
    private var isWaiting = false

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self)
      guard window != nil, let table, let clip = table.enclosingScrollView?.contentView else { return }
      for view in [table, clip] as [NSView] {
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(measureSoon), name: NSView.frameDidChangeNotification, object: view)
      }
      measureSoon()
    }

    private var table: NSTableView? {
      var view = superview
      while let next = view, !(next is NSTableView) { view = next.superview }
      return view as? NSTableView
    }

    /// After the current update, when the table has laid out its rows.
    @objc func measureSoon() {
      guard !isWaiting else { return }
      isWaiting = true
      Task {
        isWaiting = false
        if let table { report(table) }
      }
    }
  }
}

/// How high the rows of the list are. A new row is taken to be like the others of its kind.
@Observable private final class RowHeights {
  private var room = 0.0
  private var known: [SidebarView.Row.ID: Double] = [:]
  private var usual: [String: Double] = [:]
  @ObservationIgnored private weak var list: NSScrollView?

  /// The next change to the list fades in.
  func fade() {
    let fade = CATransition()
    fade.duration = 0.15
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    list?.contentView.layer?.add(fade, forKey: "shelf")
  }

  func gap(in rows: [SidebarView.Row]) -> Double {
    max(1, room - rows.reduce(0) { $0 + ($1.id == .gap ? 0 : known[$1.id] ?? usual[$1.kind] ?? 0) })
  }

  func note(_ table: NSTableView, of rows: [SidebarView.Row]) {
    guard let scroll = table.enclosingScrollView, table.numberOfRows == rows.count, !rows.isEmpty else { return }
    list = scroll
    let insets = scroll.contentInsets
    let visible = scroll.contentView.bounds.height - insets.top - insets.bottom - 2 * table.rect(ofRow: 0).minY
    if abs(room - visible) > 0.5 { room = visible }
    var (known, usual) = (known, usual)
    for (index, row) in rows.enumerated() where row.id != .gap {
      let height = table.rect(ofRow: index).height
      known[row.id] = height
      usual[row.kind] = height
    }
    if known != self.known { self.known = known }
    if usual != self.usual { self.usual = usual }
  }
}

/// Keeps the list from taking the keyboard, and with it the strong blue selection that comes and
/// goes with focus. Typing stays in the message box while you move between threads.
private struct CalmSelection: NSViewRepresentable {
  final class Finder: NSView {
    private var observation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      var view = superview
      while let next = view, !(next is NSTableView) {
        // Editing a title gives the list focus all the same.
        if let row = next as? NSTableRowView {
          observation = row.observe(\.isEmphasized) { row, _ in MainActor.assumeIsolated { if row.isEmphasized { row.isEmphasized = false } } }
        }
        view = next.superview
      }
      (view as? NSTableView)?.refusesFirstResponder = true
    }
  }

  func makeNSView(context: Context) -> Finder { Finder() }
  func updateNSView(_ view: Finder, context: Context) {}
}
