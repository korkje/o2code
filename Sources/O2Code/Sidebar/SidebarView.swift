import O2Core
import SwiftUI
import T3Kit
import UniformTypeIdentifiers

struct SidebarView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.accessibilityReduceMotion) private var reducesMotion
  /// A table in a window that is not on a screen never ends its animations, so test runs go without.
  static var moves = !AppModel.isStudio
  @State private var heights = RowHeights()
  @State private var live = LiveDrag<Row.ID>()
  /// The first threads to arrive are simply there. Later changes move.
  @State private var isFilled = false
  @FocusState private var isSearching: Bool
  @State private var isFolderOver = false
  let isHidden: Bool

  var body: some View {
    @Bindable var model = model
    // Once a minute is enough: it moves "4m" along and wakes snoozed threads.
    TimelineView(.periodic(from: .now, by: 60)) { context in
      list(model.shelves(now: context.date), now: context.date)
    }
    .searchable(text: search, placement: .sidebar, prompt: "Search")
    .searchFocused($isSearching)
    .onChange(of: isSearching) { model.isSearchFocused = isSearching }
    .task(id: model.search) { await model.threadSearch.run(model.search, on: model.servers) }
    .overlay { if isFolderOver { FolderHint() } }
    .onDrop(of: [.folder], isTargeted: $isFolderOver, perform: addFolders)
    .task(id: model.servers.contains { $0.shell.isLoaded }) {
      guard model.servers.contains(where: \.shell.isLoaded) else { return }
      try? await Task.sleep(for: .seconds(0.5))
      isFilled = true
    }
    .safeAreaBar(edge: .bottom, spacing: 0) { SidebarFooter() }
    .toolbar {
      ToolbarItemGroup {
        // There is nothing to filter while the list is hidden, but a new thread can be started.
        if !isHidden { FilterMenu() }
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

  /// Folders from the Finder become projects.
  private func addFolders(_ providers: [NSItemProvider]) -> Bool {
    guard model.localServer != nil else { return false }
    for provider in providers {
      _ = provider.loadObject(ofClass: URL.self) { url, _ in
        guard let url, url.hasDirectoryPath else { return }
        Task { @MainActor in await model.addProject(at: url) }
      }
    }
    return true
  }

  /// One row of the list. It is a single run of rows, headers included, because a list takes no
  /// drop after the last row of a run that something else follows.
  enum Row: Identifiable {
    case header(ThreadSummary.Shelf, Closeness = .init())
    case thread(ThreadSummary, ThreadSummary.Shelf, Place = .list)
    case group(ThreadGroup, [ThreadSummary])
    case folder(ProjectFolder)
    /// Shows all of a folder, or its first few again.
    case rest(ProjectFolder)
    case gap
    case more(Int)
    case draft(UnsentDraft)
    case result(ThreadResult)
    /// Tells that the list is narrowed down, and ends that.
    case filter
    case recent(String)
    case recentHeader

    enum Place: Equatable { case list, folder, group(ThreadGroup) }

    /// Headers with nothing between them stand closer, as lines of one list.
    struct Closeness: Equatable {
      static let step = 4.0
      var above = false, below = false
      var less: Double { (above ? Self.step : 0) + (below ? Self.step : 0) }
    }

    /// How much lower this row is than others of its kind.
    var less: Double { if case .header(_, let closeness) = self { closeness.less } else { 0 } }

    enum ID: Hashable {
      /// A thread that starts or finishes a run can cross the whole list. It counts as another row
      /// then, which fades from one place to the other, as in T3.
      case header(ThreadSummary.Shelf), thread(Ref, isWorking: Bool), group(String), folder(String), rest(String), gap, more, draft(String), result(Ref), filter, recent(String), recentHeader
    }

    var id: ID {
      switch self {
      case .header(let shelf, _): .header(shelf)
      case .thread(let thread, let shelf, _): .thread(thread.ref, isWorking: shelf == .working)
      case .group(let group, _): .group(group.id)
      case .folder(let folder): .folder(folder.id)
      case .rest(let folder): .rest(folder.id)
      case .gap: .gap
      case .more: .more
      case .draft(let draft): .draft(draft.id)
      case .result(let result): .result(result.id)
      case .filter: .filter
      case .recent(let words): .recent(words)
      case .recentHeader: .recentHeader
      }
    }

    /// Rows of one kind are equally high.
    var kind: String {
      switch self {
      case .header: "header"
      case .thread(let thread, let shelf, let place): "thread \(thread.branch != nil) \(place == .folder || shelf.isQuiet)"
      case .group, .folder: "fold"
      case .draft: "draft"
      case .rest, .gap, .more, .result, .filter, .recent, .recentHeader: "\(id)"
      }
    }
  }

  private func rows(_ shelves: ThreadShelves) -> [Row] {
    if !model.search.isEmpty { return (isFiltered ? [.filter] : []) + model.found.map(Row.result) }
    if isSearching, !model.threadSearch.recent.isEmpty { return [.recentHeader] + model.threadSearch.recent.map(Row.recent) }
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

    var rows: [Row] = (isFiltered ? [.filter] : []) + model.listedDrafts.map(Row.draft)
    let hasPinned = !shelves.pinned.isEmpty || isDragging
    if !rows.isEmpty, !hasPinned, !shelves.active.isEmpty || model.groupsFolders { rows.append(.header(.active)) }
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
    var isBelowClosed = false
    for shelf in bottom {
      let shown = threads(model.rows(of: shelf, in: shelves), shelf)
      rows += [.header(shelf, .init(above: isBelowClosed, below: shown.isEmpty && shelf != bottom.last))] + shown
      isBelowClosed = shown.isEmpty
    }
    let hidden = shelves.settled.count - model.settledLimit
    if hidden > 0, model.openShelves.contains(.settled), model.search.isEmpty { rows.append(.more(min(25, hidden))) }
    return rows
  }

  /// Where the thread or group that is dragged may land.
  private func rules(_ rows: [Row]) -> LiveDrag<Row.ID>.Rules {
    .init(ids: rows.map(\.id), allows: { allows(at: $0, in: rows) }, takes: { takes(rows[$0]) })
  }

  private func allows(at index: Int, in rows: [Row]) -> Bool {
    guard model.search.isEmpty, index > 0 else { return false }
    let (above, below) = (rows[index - 1], rows[safe: index])
    switch above {
    case .gap, .filter, .draft, .recent, .recentHeader, .result: return false
    default: break
    }
    switch below {
    case .draft, .filter, .rest, .more, .header(.pinned, _), .thread(_, _, .folder): return false
    default: break
    }
    /// The rows of the same shelf, above and below.
    func isHeader(_ row: Row) -> Bool { switch row { case .header, .gap: true; default: false } }
    let before = rows[..<index].reversed().prefix { !isHeader($0) }, after = rows[index...].prefix { !isHeader($0) }

    if let drag = model.draggedGroup {
      if case .thread(_, _, .group)? = below { return false }
      // Active groups stand above the active threads.
      let isBelowThread = before.contains { if case .thread(_, _, .list) = $0 { true } else { false } }
      return place(at: index, in: rows, forGroup: true).shelf == drag.shelf && drag.shelf != .settled && !(drag.shelf == .active && isBelowThread)
    }
    guard let ref = model.dragged, let thread = model.thread(ref), thread.shelf(at: .now) != .working else { return false }
    if case .thread(_, _, .group(let group))? = below { return group.id != thread.group?.id }
    switch place(at: index, in: rows, forGroup: false).shelf {
    case .pinned: return true
    case .active:
      if Choices.shared.groupsByProject { return thread.pinnedAt != nil || thread.shelf(at: .now) != .active ? isHeader(above) : false }
      return !after.contains { if case .group = $0 { true } else { false } }
    // By time, so it says only that the thread goes there.
    case .settled: return isHeader(above)
    case .working, .snoozed: return false
    }
  }

  private func takes(_ row: Row) -> Bool {
    guard let ref = model.dragged, let thread = model.thread(ref) else { return false }
    return switch row {
    case .group(let group, let members): group.id != thread.group?.id && model.rows(of: group, members).isEmpty
    case .folder(let folder): folder.project(for: ref, model) != nil
    default: false
    }
  }

  /// The drag ends over the list or a heading. Where the rows have made room counts, not what is under the pointer.
  private func drop(in rows: [Row], at index: Int? = nil) {
    guard live.isActive else {
      if let index { drop(at: index, in: rows) }
      return
    }
    switch live.drop() {
    case .before(let index)?: drop(at: index, in: rows)
    case .into(let index)?:
      guard let ref = model.dragged else { return }
      switch rows[index] {
      case .group(let group, _): model.setGroup([ref], to: group)
      case .folder(let folder): if let project = folder.project(for: ref, model) { model.relocation = Relocation(ref, to: .project(project.id)) }
      default: break
      }
    case nil: break
    }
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
      case .header(let shelf, _): place = (shelf, 0)
      case .thread(_, _, .list): if place.shelf != .active || !forGroup { place.index += 1 }
      case .group: if place.shelf != .active || forGroup { place.index += 1 }
      case .thread, .gap, .more, .folder, .rest, .draft, .result, .filter, .recent, .recentHeader: break
      }
    }
    return place
  }

  private var isFiltered: Bool { model.serverFilter != nil || !model.filteredProjects.isEmpty }

  private func list(_ shelves: ThreadShelves, now: Date) -> some View {
    let rows = rows(shelves)
    let numbers = model.showsNumbers ? Dictionary(model.visiblePlaces.prefix(9).enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: { first, _ in first }) : [:]
    live.tell(rules(rows))
    return List(selection: selection) {
      ForEach(rows) { row in
        switch row {
        case .header(let shelf, let closeness): header(shelf, shelves, closeness) { drop(in: rows) }
        case .thread(let thread, let shelf, let place): self.row(thread, on: shelf, place, now, number: numbers[.thread(thread.ref)])
        case .group(let group, let members): GroupHeader(group: group, members: members, isTargeted: live.into == row.id) { drop(in: rows) }.itemProvider { drag(group, members) }
        case .folder(let folder): FolderHeader(folder: folder, isTargeted: live.into == row.id) { drop(in: rows) }
        case .rest(let folder):
          Button(model.fullFolders.contains(folder.id) ? "Show Less" : "Show \(folder.threads.count - ProjectFolder.preview) More") { model.toggleAll(of: folder) }
            .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).padding(.leading, 21).padding(.vertical, 4)
            .selectionDisabled()
        case .draft(let draft):
          DraftRow(draft: draft, number: numbers[draft.place]).background(CalmSelection()).tag(Ref(draft: draft))
        case .result(let result): self.row(result.thread, on: result.thread.shelf(at: now), .list, now, number: nil, result: result)
        case .filter: FilterRow()
        case .recentHeader: RecentHeader()
        case .recent(let words):
          Button { model.search = words } label: { Label(words, systemImage: "clock").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect) }
            .buttonStyle(.plain).padding(.vertical, 4).selectionDisabled()
        case .gap: ShelfGap(rows: rows, heights: heights)
        case .more(let count):
          Button("Show \(count) More") { model.settledLimit += 25 }
            .buttonStyle(.plain).foregroundStyle(.secondary).padding(.vertical, 6)
            .selectionDisabled()
        }
      }
      .onInsert(of: [.sidebarThread, .sidebarGroup]) { index, _ in drop(in: rows, at: index) }
    }
    // A drag moves the rows itself.
    .onChange(of: model.foundIndex) { if let index = model.foundIndex { heights.show(row: index + (isFiltered ? 1 : 0)) } }
    .animation(Self.moves && isFilled && !reducesMotion && model.dragged == nil && model.draggedGroup == nil && !live.isActive ? .easeOut(duration: 0.15) : nil, value: rows.map(\.id))
    .environment(\.defaultMinListRowHeight, 1)
    // A list that fits stays still.
    .scrollBounceBehavior(.basedOnSize)
    .contextMenu(forSelectionType: Ref.self) { refs in
      if refs.count == 1, let draft = refs.first.flatMap(draft) {
        if let path = model.project(draft.projectRef)?.path { Button("Copy Path", systemImage: "doc.on.doc") { model.copy(path) } }
        Button("Discard Draft", systemImage: "xmark") { model.discard(draft) }
      } else if !refs.isEmpty { ThreadMenu(refs: model.visibleOrder.map(\.ref).filter(refs.contains)) }
    } primaryAction: { refs in
      if refs.count == 1, refs.first.flatMap(draft) == nil { model.renaming = refs.first }
    }
    .overlay {
      if model.servers.contains(where: \.shell.isLoaded) {
        if !model.search.isEmpty {
          if model.found.isEmpty { NothingFound() }
        } else if shelves.pinned.isEmpty, shelves.active.isEmpty, shelves.working.isEmpty, shelves.snoozed.isEmpty, model.listedDrafts.isEmpty, !isSearching {
          NoThreads(hasSettled: !shelves.settled.isEmpty)
        }
      }
    }
  }

  private func draft(_ ref: Ref) -> UnsentDraft? { model.listedDrafts.first { Ref(draft: $0) == ref } }

  private func drag(_ group: ThreadGroup, _ members: [ThreadSummary]) -> NSItemProvider? {
    guard model.search.isEmpty, let first = members.first else { return nil }
    let shelf = model.shelves(now: .now).pinned.contains { $0.ref == first.ref } ? ThreadSummary.Shelf.pinned : .active
    model.dragStarted(group, on: shelf)
    live.start([.group(group.id)] + model.rows(of: group, members).map { .thread($0.ref, isWorking: false) })
    return .inApp(.sidebarGroup)
  }

  @ViewBuilder private func header(_ shelf: ThreadSummary.Shelf, _ shelves: ThreadShelves, _ closeness: Row.Closeness, drop: @escaping () -> Void) -> some View {
    switch shelf {
    case .pinned: ShelfHeader(title: "Pinned").modifier(DropTarget(drop: drop))
    case .active: ShelfHeader(title: Choices.shared.groupsByProject ? "Projects" : "Threads").modifier(DropTarget(drop: drop))
    case .working, .snoozed, .settled:
      let header = ShelfHeader(
        title: shelf.rawValue.capitalized, count: shelves[shelf].count,
        isOpen: model.openShelves.contains(shelf) || !model.search.isEmpty, closeness: closeness
      ) { toggle(shelf, among: shelves) }
      if shelf == .settled { header.modifier(DropTarget(drop: drop)) } else { header }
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
        if !model.search.isEmpty, let index = model.foundIndex, let result = model.found[safe: index] { return [result.id] }
        return switch model.destination {
        case .thread(let ref): [ref]
        case .newThread: Set(model.listedDrafts.filter { $0.place == model.destination }.map(Ref.init(draft:)))
        default: []
        }
      },
      set: { refs in
        if refs.count == 1, let draft = refs.first.flatMap(draft) {
          model.picked = []
          return model.open(draft)
        }
        let refs = refs.filter { draft($0) == nil }
        if refs.count == 1, !model.search.isEmpty, let result = model.found.first(where: { $0.id == refs.first }) {
          model.picked = []
          return model.open(result)
        }
        model.picked = refs.count > 1 ? refs : []
        if refs.count == 1, let ref = refs.first { model.destination = .thread(ref) }
      })
  }

  private func row(_ thread: ThreadSummary, on shelf: ThreadSummary.Shelf, _ place: Row.Place, _ now: Date, number: Int?, result: ThreadResult? = nil) -> some View {
    let server = model.server(thread.serverId)
    let project = server?.project(thread.projectId)
    return ThreadRow(
      thread: thread, shelf: shelf, project: project, picture: model.picture(of: project), agent: server?.agent(thread.model?.agentId),
      machine: model.servers.count > 1 && server?.isThisMac != true ? server?.name : nil, now: now, isInFolder: place == .folder,
      isResult: result != nil, snippet: result?.snippet, number: number)
      .padding(.leading, place == .list || place == .folder ? 0 : 14)
      .background(CalmSelection { live.table = $0 })
      .modifier(FileTarget(thread: thread.ref))
      .itemProvider {
        guard model.renaming == nil else { return nil }
        model.dragStarted(thread.ref)
        if result == nil { live.start([.thread(thread.ref, isWorking: shelf == .working)]) }
        return .inApp(.sidebarThread)
      }
      .tag(thread.ref)
  }

}

extension Ref {
  /// Lets drafts stand in the list's selection, which is made of threads.
  init(draft: UnsentDraft) { self.init(server: "draft", id: draft.id) }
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

/// Takes a thread that is let go over a header. A list ignores SwiftUI's own drop areas on its rows, so
/// this is an AppKit view behind it.
private struct DropTarget: ViewModifier {
  let drop: () -> Void

  func body(content: Content) -> some View {
    content
      .background(DropArea(type: .init(UTType.sidebarThread.identifier), isTargeted: .constant(false)) { _ in drop() })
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
  var closeness = SidebarView.Row.Closeness()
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
    .padding(.top, closeness.above ? -SidebarView.Row.Closeness.step : 0)
    .padding(.bottom, closeness.below ? -SidebarView.Row.Closeness.step : 0)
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
  let folder: ProjectFolder
  let isTargeted: Bool
  let drop: () -> Void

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
    .background(DropArea(type: .init(UTType.sidebarThread.identifier), isTargeted: .constant(false)) { _ in drop() })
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

  private func newThread(_ project: Project) -> some View {
    Button("New Thread", systemImage: "square.and.pencil") { model.newThread(in: project.ref) }
  }
}

extension ProjectFolder {
  /// The project that a thread dropped here would move to, which is asked about first. A folder can hold
  /// clones on several machines.
  fileprivate func project(for ref: Ref, _ model: AppModel) -> Project? {
    guard model.canRelocate(ref), let thread = model.thread(ref), let project else { return nil }
    return model.projectsToMove(ref).first { $0.id != thread.projectId && ($0.ref == project.ref || $0.repository != nil && $0.repository == project.repository) }
  }
}

private struct GroupHeader: View {
  @Environment(AppModel.self) private var model
  let group: ThreadGroup
  let members: [ThreadSummary]
  let isTargeted: Bool
  let drop: () -> Void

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
    .background(DropArea(type: .init(UTType.sidebarThread.identifier), isTargeted: .constant(false)) { _ in drop() })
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
    case .unread: .softGreen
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
      view.before = { heights.top = $0 }
      view.measureSoon()
    }
  }

  final class ProbeView: NSView {
    var report: (NSTableView) -> Void = { _ in }
    /// Told where the list stood, before it is corrected for what now covers it.
    var before: (Double) -> Void = { _ in }
    private var isWaiting = false
    private var insets: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self)
      insets = nil
      guard window != nil, let table, let clip = table.enclosingScrollView?.contentView else { return }
      for view in [table, clip] as [NSView] {
        view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(measureSoon), name: NSView.frameDidChangeNotification, object: view)
      }
      // What comes or goes in the bar below the list changes no frame, only how much of the list it covers.
      insets = table.enclosingScrollView?.observe(\.contentInsets, options: .prior) { [weak self] scroll, change in
        let isPrior = change.isPrior
        MainActor.assumeIsolated { if isPrior { self?.before(scroll.contentView.bounds.minY) } else { self?.measureSoon() } }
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
  @ObservationIgnored private var covered: Double?
  /// Where the list stood when what covers it last changed.
  @ObservationIgnored var top: Double?
  @ObservationIgnored private var lift: Lift?

  /// The list makes room for what came in the bar below it, or takes it back.
  private struct Lift {
    let link: CADisplayLink
    let start = CACurrentMediaTime()
    var room: (from: Double, to: Double)
    let top: (from: Double, to: Double)
  }

  /// The next change to the list fades in.
  func fade() {
    let fade = CATransition()
    fade.duration = 0.15
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    list?.contentView.layer?.add(fade, forKey: "shelf")
  }

  func show(row: Int) { (list?.documentView as? NSTableView)?.scrollRowToVisible(row) }

  func gap(in rows: [SidebarView.Row]) -> Double { max(1, room - height(of: rows)) }

  private func height(of rows: [SidebarView.Row]) -> Double {
    rows.reduce(0) { $0 + ($1.id == .gap ? 0 : (known[$1.id] ?? usual[$1.kind] ?? $1.less) - $1.less) }
  }

  /// The table moves no rows below a gap by itself, so the gap changes a little with each frame.
  private func move(_ table: NSTableView, from: Double, to: Double, top: (from: Double, to: Double)) {
    guard let screen = table.window?.screen ?? NSScreen.main else { return room = to }
    let link = screen.displayLink(target: self, selector: #selector(step))
    lift = Lift(link: link, room: (from, to), top: top)
    link.add(to: .main, forMode: .common)
    step()
  }

  @objc private func step() {
    guard let lift else { return }
    let time = min(1, (CACurrentMediaTime() - lift.start) / 0.25)
    let part = 1 - pow(1 - time, 3)
    var now = Transaction()
    now.disablesAnimations = true
    withTransaction(now) { room = lift.room.from + (lift.room.to - lift.room.from) * part }
    if lift.top.from != lift.top.to, let list {
      list.contentView.scroll(to: NSPoint(x: list.contentView.bounds.minX, y: lift.top.from + (lift.top.to - lift.top.from) * part))
      list.reflectScrolledClipView(list.contentView)
    }
    guard time == 1 else { return }
    lift.link.invalidate()
    self.lift = nil
  }

  func note(_ table: NSTableView, of rows: [SidebarView.Row]) {
    guard let scroll = table.enclosingScrollView, table.numberOfRows == rows.count, !rows.isEmpty else { return }
    list = scroll
    let insets = scroll.contentInsets
    // The list leaves room above its first row and below its last. A table with few rows is as high as
    // the window, so what is below them then says nothing.
    let margins = table.rect(ofRow: 0).minY + min(table.frame.height - table.rect(ofRow: rows.count - 1).maxY, 10)
    let visible = scroll.contentView.bounds.height - insets.top - insets.bottom - margins
    defer { (covered, top) = (insets.bottom, nil) }
    if lift != nil {
      lift?.room.to = visible
    } else if let covered, covered != insets.bottom, room > 0, !Motion.isReduced {
      // A list at its end stays there, so that the last shelf is not under the bar.
      var clip = scroll.contentView.bounds
      if let top { clip.origin.y = top }
      let last = table.rect(ofRow: rows.count - 1).maxY
      let isAtEnd = clip.maxY - covered >= last - 1
      let end = last + min(table.frame.height - last, 10) + max(1, visible - height(of: rows)) - gap(in: rows) - (clip.height - insets.bottom)
      move(table, from: room, to: visible, top: (clip.minY, max(-insets.top, isAtEnd ? end : min(clip.minY, end))))
    } else if abs(room - visible) > 0.5 { room = visible }
    var (known, usual) = (known, usual)
    for (index, row) in rows.enumerated() where row.id != .gap {
      let height = table.rect(ofRow: index).height + row.less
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
  var found: (NSTableView) -> Void = { _ in }

  final class Finder: NSView {
    var found: (NSTableView) -> Void = { _ in }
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
      guard let table = view as? NSTableView else { return }
      table.refusesFirstResponder = true
      found(table)
    }
  }

  func makeNSView(context: Context) -> Finder {
    let finder = Finder()
    finder.found = found
    return finder
  }
  func updateNSView(_ view: Finder, context: Context) {}
}
