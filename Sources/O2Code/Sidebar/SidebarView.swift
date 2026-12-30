import SwiftUI
import T3Kit

struct SidebarView: View {
  @Environment(AppModel.self) private var model
  @State private var isAddingProject = false

  var body: some View {
    @Bindable var model = model
    // Once a minute is enough: it moves "4m" along and wakes snoozed threads.
    TimelineView(.periodic(from: .now, by: 60)) { context in
      list(model.shelves(now: context.date), now: context.date)
    }
    .searchable(text: $model.search, placement: .sidebar, prompt: "Search")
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
          Button("Add Project…", systemImage: "folder.badge.plus") { isAddingProject = true }.disabled(model.localServer == nil)
        }
        .menuIndicator(.hidden)
        .help("Filter")
        Button("New Thread", systemImage: "square.and.pencil", action: model.newThread).help("New thread")
      }
    }
    .fileImporter(isPresented: $isAddingProject, allowedContentTypes: [.folder]) { result in
      if case .success(let url) = result { Task { await model.addProject(at: url) } }
    }
  }

  private var projects: [Project] {
    model.projects.filter { model.serverFilter == nil || $0.serverId == model.serverFilter }
  }

  /// Two machines often have the same project, so the machine is named when there are several.
  private func label(_ project: Project) -> String {
    guard model.servers.count > 1, model.serverFilter == nil, let server = model.server(project.serverId) else { return project.title }
    return "\(project.title) – \(server.name)"
  }

  private func list(_ shelves: ThreadShelves, now: Date) -> some View {
    List(selection: selection) {
      if !shelves.pinned.isEmpty {
        Section("Pinned") { rows(shelves.pinned, now) }
        Section("Threads") { rows(shelves.active, now) }
      } else {
        rows(shelves.active, now)
      }
      if !(shelves.working.isEmpty && shelves.snoozed.isEmpty && shelves.settled.isEmpty) { ShelfGap(content: shelves) }
      shelf(.working, "Working", shelves, now)
      shelf(.snoozed, "Snoozed", shelves, now)
      shelf(.settled, "Settled", shelves, now)
    }
    .environment(\.defaultMinListRowHeight, 1)
    .overlay {
      if model.servers.contains(where: \.shell.isLoaded), shelves == ThreadShelves([], now: now) {
        if model.search.isEmpty { Text("No threads").foregroundStyle(.secondary) } else { ContentUnavailableView.search(text: model.search) }
      }
    }
  }

  @ViewBuilder private func shelf(_ shelf: ThreadSummary.Shelf, _ title: String, _ shelves: ThreadShelves, _ now: Date) -> some View {
    let threads = shelves[shelf]
    let isOpen = model.openShelves.contains(shelf)
    if !threads.isEmpty {
      ShelfHeader(title: title, count: threads.count, isOpen: isOpen || !model.search.isEmpty) { model.toggle(shelf) }
      rows(model.rows(of: shelf, in: shelves), now)
      if shelf == .settled, isOpen, model.search.isEmpty, threads.count > model.settledLimit {
        Button("Show \(min(25, threads.count - model.settledLimit)) More") { model.settledLimit += 25 }
          .buttonStyle(.plain).foregroundStyle(.secondary).padding(.vertical, 6)
          .selectionDisabled()
      }
    }
  }

  private var selection: Binding<Ref?> {
    Binding(
      get: { if case .thread(let ref) = model.destination { ref } else { nil } },
      set: { if let id = $0 { model.destination = .thread(id) } })
  }

  private func rows(_ threads: [ThreadSummary], _ now: Date) -> some View {
    ForEach(threads, id: \.ref) { thread in
      let server = model.server(thread.serverId)
      ThreadRow(
        thread: thread, project: server?.project(thread.projectId), agent: server?.agent(thread.model?.agentId),
        machine: model.servers.count > 1 && server?.isThisMac != true ? server?.name : nil, now: now)
        .background(CalmSelection())
        .contextMenu { ThreadActions(thread: thread) }
    }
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
      HStack(spacing: 0) {
        Button("Settings", systemImage: "gearshape") { model.destination = .settings }.help("Settings")
        Button { model.destination = .notBuilt(.pullRequests) } label: {
          Label { Text(Feature.pullRequests.title) } icon: { PullRequestIcon() }
        }
        .help(Feature.pullRequests.title)
        Button(Feature.usage.title, systemImage: Feature.usage.symbol) { model.destination = .notBuilt(.usage) }.help(Feature.usage.title)
      }
      .buttonStyle(BarButtonStyle()).labelStyle(.iconOnly)
      .glassEffect(.regular, in: .capsule)
      .frame(maxWidth: .infinity, alignment: .leading)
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

/// The sign everyone knows from GitHub, which SF Symbols lacks: a branch with an arrow back to the other.
private struct PullRequestIcon: View {
  var body: some View {
    Path { path in
      for center in [CGPoint(x: 3, y: 3), CGPoint(x: 3, y: 13), CGPoint(x: 12, y: 13)] {
        path.addEllipse(in: CGRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4))
      }
      path.move(to: CGPoint(x: 3, y: 5))
      path.addLine(to: CGPoint(x: 3, y: 11))
      path.move(to: CGPoint(x: 12, y: 11))
      path.addLine(to: CGPoint(x: 12, y: 5.5))
      path.addQuadCurve(to: CGPoint(x: 9.5, y: 3), control: CGPoint(x: 12, y: 3))
      path.addLine(to: CGPoint(x: 7, y: 3))
      path.move(to: CGPoint(x: 9, y: 0.8))
      path.addLine(to: CGPoint(x: 6.8, y: 3))
      path.addLine(to: CGPoint(x: 9, y: 5.2))
    }
    .stroke(style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
    .frame(width: 15, height: 16)
  }
}

/// Folds and unfolds a shelf at the bottom of the list.
private struct ShelfHeader: View {
  let title: String
  let count: Int
  let isOpen: Bool
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 8) {
        Text(title)
        Rectangle().fill(.separator).frame(height: 1)
        Text(count, format: .number).monospacedDigit().fontWeight(.regular)
        Image(systemName: "chevron.right").imageScale(.small).rotationEffect(.degrees(isOpen ? 90 : 0))
      }
      .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
      .frame(height: 28)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .selectionDisabled()
    .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
  }
}

/// The empty row that pushes the shelves to the bottom while the list is shorter than the window.
/// In a longer list it has no height, and the shelves follow the threads.
private struct ShelfGap: View {
  let content: ThreadShelves
  @Environment(AppModel.self) private var model
  @State private var height = 1.0

  var body: some View {
    Probe(height: $height, rows: [content.pinned.count, content.active.count, content.working.count, content.snoozed.count, content.settled.count, model.openShelves.hashValue, model.settledLimit, model.search.hashValue, model.destination.hashValue])
      .frame(height: height)
      .listRowInsets(EdgeInsets())
      .selectionDisabled()
      .accessibilityHidden(true)
  }

  private struct Probe: NSViewRepresentable {
    @Binding var height: Double
    /// Changes whenever the rows do, so the gap is measured again.
    let rows: [Int]

    func makeNSView(context: Context) -> ProbeView { ProbeView() }

    func updateNSView(_ view: ProbeView, context: Context) {
      view.report = { if abs($0 - height) > 0.5 { height = $0 } }
      view.measureSoon()
    }
  }

  final class ProbeView: NSView {
    var report: (Double) -> Void = { _ in }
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
        guard let table, let scroll = table.enclosingScrollView, table.numberOfRows > 0 else { return }
        let own = table.row(for: self)
        guard own >= 0 else { return }
        let insets = scroll.contentInsets
        let visible = scroll.contentView.bounds.height - insets.top - insets.bottom
        let others = table.rect(ofRow: table.numberOfRows - 1).maxY + table.rect(ofRow: 0).minY - table.rect(ofRow: own).height
        report(max(1, visible - others))
      }
    }
  }
}

private struct ThreadActions: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  private func run(_ command: Command) { model.run(command, on: model.server(thread.serverId)) }

  var body: some View {
    if thread.pinnedAt == nil {
      Button("Pin", systemImage: "pin") { run(.pin(threadId: thread.id)) }
    } else {
      Button("Unpin", systemImage: "pin.slash") { run(.unpin(threadId: thread.id)) }
    }
    if thread.isSettled {
      Button("Move Back to Active", systemImage: "tray.and.arrow.up") { run(.unsettle(threadId: thread.id)) }
    } else {
      Button("Settle", systemImage: "checkmark.circle") { run(.settle(threadId: thread.id)) }
    }
    Button("Mark as Unread", systemImage: "circle.badge") { run(.markUnread(threadId: thread.id)) }
    Divider()
    Button("Archive", systemImage: "archivebox") { run(.archive(threadId: thread.id)) }
  }
}

struct ThreadRow: View {
  let thread: ThreadSummary
  let project: Project?
  let agent: Agent?
  /// Named when the thread runs on another machine.
  let machine: String?
  let now: Date

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 5) {
        ProjectBadge(title: project?.title ?? "?")
        Text(project?.title ?? "Unknown project").foregroundStyle(.secondary)
        Spacer(minLength: 4)
        status.labelStyle(TightLabelStyle()).frame(height: 14)
      }
      .font(.subheadline)
      Text(thread.title).fontWeight(thread.isUnread ? .semibold : .regular)
      HStack(spacing: 4) {
        if let branch = thread.branch {
          Image(systemName: thread.worktree == nil ? "arrow.triangle.branch" : "folder.badge.gearshape").imageScale(.small)
          Text(branch).layoutPriority(1)
        }
        if let machine {
          Image(systemName: "desktopcomputer").imageScale(.small).padding(.leading, 4)
          Text(machine)
        }
        Spacer(minLength: 4)
        AgentMark(driver: agent?.driver ?? thread.model?.agentId ?? "")
      }
      .font(.subheadline).foregroundStyle(.secondary)
    }
    .lineLimit(1)
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private var status: some View {
    switch thread.status {
    case .approval: Label("Approval", systemImage: "exclamationmark.shield").foregroundStyle(.orange)
    case .question: Label("Question", systemImage: "questionmark.bubble").foregroundStyle(.orange)
    case .plan: Label("Plan", systemImage: "list.clipboard").foregroundStyle(.purple)
    case .failed: Label("Failed", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
    case .limited: Label("Limit", systemImage: "gauge.with.dots.needle.100percent").foregroundStyle(.red)
    case .waiting: Label("Waiting", systemImage: "hourglass").foregroundStyle(.secondary)
    case .working: Label("Working", systemImage: "ellipsis").symbolEffect(.variableColor.iterative).foregroundStyle(.tint)
    case .ready where thread.isUnread: Label("Done", systemImage: "checkmark.circle").foregroundStyle(.green)
    case .ready: Text(Self.age(from: thread.lastMessageAt, to: now)).foregroundStyle(.secondary).monospacedDigit()
    }
  }

  static func age(from date: Date, to now: Date) -> String {
    let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
    return switch minutes {
    case 0: "now"
    case ..<60: "\(minutes)m"
    case ..<1440: "\(minutes / 60)h"
    default: "\(minutes / 1440)d"
    }
  }
}

/// Keeps the list from taking the keyboard, and with it the strong blue selection that comes and
/// goes with focus. Typing stays in the message box while you move between threads.
private struct CalmSelection: NSViewRepresentable {
  final class Finder: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      var view = superview
      while let next = view, !(next is NSTableView) { view = next.superview }
      (view as? NSTableView)?.refusesFirstResponder = true
    }
  }

  func makeNSView(context: Context) -> Finder { Finder() }
  func updateNSView(_ view: Finder, context: Context) {}
}

private struct TightLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 4) {
      configuration.icon.imageScale(.small)
      configuration.title
    }
  }
}

/// Two letters on a colour that stays the same for a project.
struct ProjectBadge: View {
  let title: String

  var body: some View {
    Text(letters)
      .font(.system(size: 8, weight: .bold, design: .rounded))
      .foregroundStyle(color)
      .frame(width: 16, height: 14)
      .background(color.opacity(0.18), in: .rect(cornerRadius: 3.5))
      .accessibilityHidden(true)
  }

  private var letters: String {
    let words = title.split { !$0.isLetter && !$0.isNumber }
    let pair = words.count > 1 ? [words[0].first, words[1].first] : [title.first, title.last]
    return String(pair.compactMap { $0 }).uppercased()
  }

  private var color: Color {
    let palette: [Color] = [.teal, .purple, .green, .orange, .pink, .blue, .indigo, .brown]
    let sum = title.unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) }
    return palette[abs(sum % palette.count)]
  }
}

struct AgentMark: View {
  let driver: String

  var body: some View {
    switch driver {
    case let name where name.lowercased().contains("claude"): Image(systemName: "asterisk").foregroundStyle(.orange).help("Claude")
    case "codex", "fake": Image(systemName: "hexagon").help("Codex")
    case "": EmptyView()
    default: Image(systemName: "cpu").help(driver)
    }
  }
}
