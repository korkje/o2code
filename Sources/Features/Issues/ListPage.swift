import AppKit
import O2Core
import SwiftUI
import T3Kit

private struct PageLoad: Hashable {
  let filters: Filters
  let connections: [String: ObjectIdentifier]
  let projects: [ProjectName]
  let generation: Int
  let changes: Int
}

/// A saved view being named: a new one, or `old` renamed.
private struct Naming {
  var name: String
  var old: String?
}

struct ListPage: View {
  @Environment(AppModel.self) private var model
  @State private var list = IssueList()
  @State private var filters = ListPage.stored()
  @State private var selection: IssueRef?
  @State private var generation = 0
  @State private var asked = 0
  @State private var options = false
  /// The saved view picked last, and the name being typed for a new or renamed one.
  @State private var viewName = ""
  @State private var naming: Naming?
  @FocusState private var searching: Bool
  @State private var offered = Offered()
  @State private var refusal: String?
  @AppStorage("issues.savedViews") private var saved = ""

  private struct Offered {
    var labels: [String] = []
    var people: [String] = []
    var more = (labels: false, people: false)
    var failed = (labels: false, people: false)
  }

  private var servers: [Server] { model.servers.filter { filters.machine.isEmpty || $0.id == filters.machine } }
  private var projects: [ProjectName] { IssueList.projects(servers) }
  private var load: PageLoad {
    // Left out while offline, so each retry doesn't read again and coming back does.
    let connections = servers.reduce(into: [String: ObjectIdentifier]()) { $0[$1.id] = $1.isOffline ? nil : $1.connection.map(ObjectIdentifier.init) }
    return PageLoad(
      filters: filters, connections: connections, projects: projects, generation: generation, changes: Tracking.shared.generation)
  }
  private var groups: [IssueGroup] {
    Listing.groups(list.held, query: Filters.query(filters.search), projects: projects, sort: filters.sort)
  }

  /// How wide the list was dragged, or 0 for as it comes.
  @AppStorage("issues.listWidth") private var listWidth = 0.0

  var body: some View {
    GeometryReader { proxy in
      HStack(spacing: 0) {
        if selection == nil || proxy.size.width >= 760 {
          if selection == nil {
            column.frame(maxWidth: .infinity)
          } else {
            column.frame(width: ListWidth.shown(listWidth, in: proxy.size.width))
          }
        }
        if let selection {
          SplitHandle(width: $listWidth, total: proxy.size.width, isShown: proxy.size.width >= 760)
          Detail(ref: selection, dismiss: { self.selection = nil }).id(selection)
        }
      }
    }
    .task(id: load) {
      // A person typing is waited for; "Refresh" is not.
      let refresh = generation != asked
      if !refresh {
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      }
      asked = generation
      await list.load(filters, servers: servers, refresh: refresh)
    }
    .onChange(of: filters) { _, filters in Self.store(filters) }
    // The popover's choices are read here: a popover's own work never runs in a test.
    .task(id: options) { if options { await loadOffered() } }
    .onChange(of: selection) { _, selected in IssuesFeature.selected = selected }
    .onAppear { IssuesFeature.selected = selection }
    .onDisappear { IssuesFeature.selected = nil }
    .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { studio(IssueStep($0)) }
  }

  private static func stored() -> Filters {
    guard !AppModel.isStudio, let data = UserDefaults.standard.data(forKey: "issues.filters") else { return Filters() }
    return (try? JSONDecoder().decode(Filters.self, from: data)) ?? Filters()
  }

  private static func store(_ filters: Filters) {
    guard !AppModel.isStudio, let data = try? JSONEncoder().encode(filters) else { return }
    UserDefaults.standard.set(data, forKey: "issues.filters")
  }

  // MARK: The column

  private var column: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if let refusal {
        HStack {
          Text(refusal).textSelection(.enabled)
          Button("Dismiss") { self.refusal = nil }
        }.font(.callout).padding(10)
      }
      content
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var header: some View {
    VStack(spacing: 9) {
      HStack {
        SearchField("Search Issues", text: Binding(get: { filters.search }, set: { filters.search = String($0.prefix(200)) }), focus: $searching)
        Button("Filters", systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
          options.toggle()
        }.help("Filters").popover(isPresented: $options) { filterForm }
        Menu("Sort", systemImage: "arrow.up.arrow.down") {
          Picker("Sort", selection: $filters.sort) {
            Text("Recently Updated").tag("updated")
            Text("Newest").tag("created")
          }.pickerStyle(.inline)
        }.menuIndicator(.hidden).fixedSize().help("Sort")
        viewsMenu
        Button("New Issue", systemImage: "square.and.pencil") { IssuesUI.shared.composing = true }.help("New issue")
          .disabled(model.servers.isEmpty)
        Button("Refresh", systemImage: "arrow.clockwise") { generation += 1 }.keyboardShortcut("r").help("Refresh")
      }
      // As dark as the menus among them, which take no other colour.
      .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.primary)
      HStack {
        // The menu takes over where the list is narrow.
        ViewThatFits(in: .horizontal) {
          involvement.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
          involvement.pickerStyle(.menu).fixedSize()
        }
        Picker("State", selection: $filters.status) {
          Text("Open").tag("open")
          Text("Closed").tag("closed")
          Text("All").tag("all")
        }.labelsHidden().fixedSize()
        Spacer(minLength: 0)
        let count = groups.reduce(0) { $0 + $1.rows.count }
        if list.loading && count > 0 { ProgressView().controlSize(.small) }
        if count > 0 {
          Text("\(count)\(groups.contains { !$0.more.isEmpty } ? "+" : "") shown").foregroundStyle(.secondary).font(.callout).lineLimit(1).fixedSize()
        }
      }
    }.padding(12)
    // The list's own ⌘F, ahead of the menu's Find, which has no text to search here.
    .background { Button("Find") { searching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
  }

  // MARK: Saved views

  private var viewsMenu: some View {
    let views = SavedView.list(saved)
    let selected = views.first { $0.name == viewName } ?? views.first { $0.filters == filters }
    let modified = selected.map { $0.filters != filters } ?? false
    return Menu {
      ForEach(views) { view in
        Toggle(view.name, isOn: Binding(get: { view.name == selected?.name && !modified }, set: { _ in
          (viewName, filters) = (view.name, view.filters)
        }))
      }
      if !views.isEmpty { Divider() }
      Button("Save Current View…") { naming = Naming(name: filters.who == "assigned" ? filters.suggestedName : "") }
      if let selected {
        if modified {
          Button("Update Saved View") {
            saved = SavedView.store(views.map { $0.name == selected.name ? SavedView(name: $0.name, filters: filters) : $0 })
          }
        }
        Button("Rename View…") { naming = Naming(name: selected.name, old: selected.name) }
        Button("Delete View", role: .destructive) { saved = SavedView.store(views.filter { $0.name != selected.name }); viewName = "" }
      }
    } label: {
      Label(selected.map { $0.name + (modified ? " (modified)" : "") } ?? "Saved Views",
            systemImage: selected == nil ? "bookmark" : "bookmark.fill")
    }
    .menuIndicator(.hidden).fixedSize().help(selected.map { "View: \($0.name)\(modified ? ", changed" : "")" } ?? "Saved views")
    .popover(isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) { namingForm(views) }
  }

  @ViewBuilder private func namingForm(_ views: [SavedView]) -> some View {
    if let naming {
      let refusal = SavedView.refusal(naming.name, in: views, editing: naming.old)
      VStack(alignment: .leading, spacing: 10) {
        Text(naming.old == nil ? "Save View" : "Rename View").font(.headline)
        TextField("View name", text: Binding(get: { naming.name }, set: { self.naming?.name = String($0.prefix(60)) }))
          .onSubmit(keepName)
        if !naming.name.isEmpty, let refusal { Text(refusal).font(.callout).foregroundStyle(.secondary) }
        HStack {
          Spacer()
          Button("Cancel") { self.naming = nil }.keyboardShortcut(.cancelAction)
          Button("Save", action: keepName).keyboardShortcut(.defaultAction).disabled(refusal != nil)
        }
      }.padding(16).frame(width: 260)
    }
  }

  private func keepName() {
    guard let naming else { return }
    let views = SavedView.list(saved), name = naming.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard SavedView.refusal(name, in: views, editing: naming.old) == nil else { return }
    if let old = naming.old {
      saved = SavedView.store(views.map { view in
        var view = view
        if view.name == old { view.name = name }
        return view
      })
    } else {
      saved = SavedView.store(views + [SavedView(name: name, filters: filters)])
    }
    (viewName, self.naming) = (name, nil)
  }

  /// Whether anything but the search and the order narrows the list.
  private var isFiltered: Bool {
    var plain = Filters()
    plain.search = filters.search
    plain.sort = filters.sort
    return plain != filters
  }

  private var involvement: some View {
    Picker("Involvement", selection: $filters.who) {
      Text("Everyone").tag("all")
      Text("Assigned to Me").tag("assigned")
      Text("Opened by Me").tag("authored")
      Text("Mentioning Me").tag("mentioned")
    }.labelsHidden()
  }

  // MARK: What the list shows

  private var everyProjectHidden: Bool {
    !projects.isEmpty && projects.allSatisfy { filters.hidden.contains(Filters.projectKey($0.server, $0.id)) }
  }

  private var problems: [String] {
    var found = [String]()
    for server in servers {
      if list.offline.contains(server.id) { found.append("\(server.name) is offline.") }
      else if list.outdated.contains(server.id) { found.append("Update T3 Code on \(server.name) to browse its issues.") }
      else if let failure = list.failures[server.id] { found.append(servers.count > 1 ? "\(server.name): \(failure)" : failure) }
    }
    return found
  }

  @ViewBuilder private var content: some View {
    let groups = groups
    let rows = groups.contains { !$0.rows.isEmpty }
    // A group with something to say is shown even without rows.
    let speaks = groups.contains { !$0.tracker.configured || !$0.errors.isEmpty || !$0.more.isEmpty }
    if !rows && !speaks {
      empty(groups).frame(maxHeight: .infinity)
    } else if !rows, groups.count == 1, let group = groups.first, group.more.isEmpty, let reason = reason(group) {
      // The only tracker there is has nothing but bad news, so that takes the page.
      unavailable("Couldn’t Load Issues", "exclamationmark.triangle", ([reason] + problems).joined(separator: "\n")) {
        if !group.tracker.configured { SetUp(kind: group.tracker.kind) }
        Button("Try Again") { generation += 1 }
      }.frame(maxHeight: .infinity)
    } else {
      if !problems.isEmpty {
        VStack(alignment: .leading) {
          ForEach(problems, id: \.self) { Text($0).textSelection(.enabled) }
          HStack {
            if rows { Text("Showing the issues that loaded.").foregroundStyle(.secondary) }
            Button("Retry") { generation += 1 }
          }
        }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(10)
      }
      List(selection: $selection) {
        ForEach(groups) { group in
          Section {
            ForEach(group.rows) { issue in
              IssueRow(
                issue: issue, showsScope: Set(group.rows.map(\.ref.scope)).count > 1,
                machine: servers.count > 1 ? model.server(issue.ref.server)?.name : nil
              )
              .tag(issue.ref).contextMenu { menu(issue) }
            }
            footer(group)
          } header: { Text(title(group)) }
        }
      }.listStyle(.inset)
    }
  }

  /// Why a group has no issues. What the tracker says holds for all of its projects.
  private func reason(_ group: IssueGroup) -> String? {
    if !group.tracker.configured { return group.tracker.detail.isEmpty ? "This tracker cannot be read right now." : group.tracker.detail }
    return group.errors.isEmpty ? nil : group.errors.map { "\($0.error.title): \($0.error.message)" }.joined(separator: "\n")
  }

  private func title(_ group: IssueGroup) -> String {
    let tracker = group.tracker
    let projects = tracker.projectCount == 1 ? "1 project" : "\(tracker.projectCount) projects"
    return "\(tracker.name) · \(tracker.host) · \(projects)  \(group.rows.count)"
  }

  @ViewBuilder private func footer(_ group: IssueGroup) -> some View {
    if !group.tracker.configured {
      VStack(alignment: .leading, spacing: 4) {
        Text(group.tracker.detail.isEmpty ? "This tracker cannot be read right now." : group.tracker.detail).textSelection(.enabled)
        SetUp(kind: group.tracker.kind)
      }.font(.callout).selectionDisabled()
    }
    ForEach(Array(group.errors.filter { group.tracker.configured || $0.error.message != group.tracker.detail }.enumerated()), id: \.offset) { _, problem in
      Label { Text(naming: "\(problem.error.title): \(problem.error.message)") } icon: { Image(systemName: "exclamationmark.triangle") }.font(.callout).textSelection(.enabled).selectionDisabled()
    }
    if group.tracker.configured && group.rows.isEmpty && group.errors.isEmpty {
      Text("Nothing matches that.").font(.callout).foregroundStyle(.secondary).selectionDisabled()
    }
    if !group.more.isEmpty {
      let failure = group.more.compactMap { list.pages[$0]?.moreFailure(host: group.tracker.host) }.first
      HStack {
        if let failure { Text(failure).font(.callout).textSelection(.enabled) }
        Button(list.loadingMore.contains(group.id) ? "Loading…" : failure == nil ? "Load More" : "Retry") {
          Task { await list.loadMore(group, servers: model.servers) }
        }.disabled(list.loadingMore.contains(group.id))
      }.frame(maxWidth: .infinity).selectionDisabled().listRowSeparator(.hidden, edges: .bottom)
    }
  }

  @ViewBuilder private func empty(_ groups: [IssueGroup]) -> some View {
    if model.servers.isEmpty {
      ContentUnavailableView("No Machines", systemImage: Page.issues.symbol, description: Text("Add a machine to see its issues."))
    } else if list.loading && list.failures.isEmpty {
      ProgressView("Loading issues…")
    } else if !servers.isEmpty && servers.allSatisfy({ list.offline.contains($0.id) }) {
      unavailable("Offline", "network.slash", problems.joined(separator: "\n")) {
        Button("Try Again") { generation += 1 }
      }
    } else if !servers.isEmpty && servers.allSatisfy({ list.outdated.contains($0.id) }) {
      unavailable("Issues Unavailable", Page.issues.symbol, problems.joined(separator: "\n")) {
        Button("Open T3 Code", action: T3App.open)
        Button("Try Again") { generation += 1 }
      }
    } else if everyProjectHidden {
      unavailable("Every Project Is Hidden", "eye.slash", "") {
        Button("Show All Projects") { filters.hidden = [] }
      }
    } else if !problems.isEmpty && groups.isEmpty {
      unavailable("Couldn’t Load Issues", "exclamationmark.triangle", problems.joined(separator: "\n")) {
        Button("Try Again") { generation += 1 }
      }
    } else if groups.isEmpty && !isFiltered && filters.search.isEmpty {
      unavailable(
        "No Trackers to Read", Page.issues.symbol,
        "Add a project whose remote is on a supported tracker, or connect Linear or Jira in T3 Code."
      ) {
        Button("Open T3 Code", action: T3App.open)
        Button("Try Again") { generation += 1 }
      }
    } else {
      unavailable(
        "No Issues", Page.issues.symbol,
        filters.search.isEmpty ? "No issues under these filters." : "Nothing matches that."
      ) {
        if filters != Filters() { Button("Clear Filters") { filters = Filters() } }
        Button("Try Again") { generation += 1 }
      }
    }
  }

  private func unavailable(_ title: String, _ symbol: String, _ text: String, @ViewBuilder actions: () -> some View) -> some View {
    ContentUnavailableView {
      Label(title, systemImage: symbol)
    } description: {
      if !text.isEmpty { Text(naming: text).textSelection(.enabled) }
    } actions: {
      actions()
    }
  }

  @ViewBuilder private func menu(_ issue: Issue) -> some View {
    // The panel on the right holds several at once, in tabs.
    Button("Open in Side Panel", systemImage: "sidebar.right") {
      model.show(Panel(.issue, issue.ref.panelValue, title: issue.displayKey))
    }
    Divider()
    Button("Start Thread", systemImage: "square.and.pencil") { Handoff.start(issue, in: model) }
    Button("Link to Thread…", systemImage: "link.badge.plus") { IssuesUI.shared.linking = issue }
    Divider()
    IssueLinkItems(url: issue.url, key: issue.displayKey)
  }

  // MARK: Filters

  private var filterForm: some View {
    Form {
      Picker("Machine", selection: $filters.machine) {
        Text("All Machines").tag("")
        ForEach(model.servers) { Text($0.name).tag($0.id) }
      }
      LabeledContent("Projects") {
        Menu(filters.hidden.isEmpty ? "All" : "\(filters.hidden.count) Hidden") {
          let machines = Dictionary(model.servers.map { ($0.id, $0.name) }) { $1 }
          ForEach(Listing.projectChoices(projects, machines: machines), id: \.self) { project in
            let key = Filters.projectKey(project.server, project.id)
            Toggle(project.title, isOn: Binding(
              get: { !filters.hidden.contains(key) },
              set: { shown in filters.hidden = (shown ? filters.hidden.filter { $0 != key } : filters.hidden + [key]).sorted() }))
          }
          Divider()
          Button("Show All Projects") { filters.hidden = [] }.disabled(filters.hidden.isEmpty)
        }
      }
      if list.trackers.count > 1 || !filters.host.isEmpty {
        Picker("Host", selection: $filters.host) {
          Text("All Hosts").tag("")
          ForEach(list.trackers, id: \.key) { tracker in
            Text("\(tracker.name) (\(tracker.host))").tag(tracker.host).selectionDisabled(!tracker.configured)
          }
          if !filters.host.isEmpty && !list.trackers.contains(where: { $0.host == filters.host }) {
            Text(filters.host).tag(filters.host)
          }
        }
      }
      LabeledContent("Labels") {
        let chosen = Set(filters.labels)
        Menu(chosen.isEmpty ? "Any" : chosen.count == 1 ? filters.labels[0] : "\(chosen.count) Labels") {
          let all = Set(offered.labels).union(chosen).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
          if offered.failed.labels { Text("The labels could not be read") }
          else if all.isEmpty { Text("No labels found") }
          ForEach(all, id: \.self) { label in
            Toggle(label, isOn: Binding(get: { chosen.contains(label) }, set: { on in
              filters.labels = Array((on ? chosen.union([label]) : chosen.subtracting([label])).sorted().prefix(20))
            }))
          }
          if offered.more.labels { Text("More labels exist than are listed here.") }
        }
      }
      Picker("Assignee", selection: $filters.assignee) {
        Text("Anyone").tag("")
        ForEach(Set(offered.people + [filters.assignee]).subtracting([""]).sorted(), id: \.self) { Text($0).tag($0) }
      }
      if offered.failed.people { Text("The people could not be read.").foregroundStyle(.secondary) }
      if offered.more.people { Text("More people exist than are listed here.").foregroundStyle(.secondary) }
      HStack {
        Spacer()
        Button("Clear Filters") { filters = Filters() }
        Button("Done") { options = false }.keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(width: 340)
    // Otherwise it opens with the caret in the name of a view to save.
    .onAppear { DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) } }
  }

  /// The labels and people there are to choose from, read per repository and team.
  private func loadOffered() async {
    var labels = Set<String>(), people = Set<String>()
    var found = Offered()
    var read = 0, failed = 0
    for (server, scope) in Listing.filterScopes(list.held, projects: projects) {
      let input: JSON = [
        "projectId": JSON(scope.project), "tracker": JSON(scope.tracker), "host": JSON(scope.host), "scope": JSON(scope.scope),
      ]
      do {
        let result = try await Tracking.shared.call("issues.candidates", input, on: model.server(server))
        labels.formUnion(result.items("labels").map { $0.text("name") })
        people.formUnion(result.items("assignees").map { $0.text("login") })
        if result.has("truncated") { found.more = (true, true) }
        read += 1
      } catch { failed += 1 }
      if Task.isCancelled { return }
    }
    found.labels = labels.subtracting([""]).sorted()
    found.people = people.subtracting([""]).sorted()
    found.failed = (read == 0 && failed > 0, read == 0 && failed > 0)
    offered = found
  }

  // MARK: Studio

  private func studio(_ step: IssueStep) {
    let rows = groups.flatMap(\.rows)
    switch step.what {
    case "select":
      selection = step.argument.isEmpty ? rows.first?.ref : rows.first { $0.displayKey == step.argument || $0.title.contains(step.argument) }?.ref
    case "close": selection = nil
    case "filters": options = true
    case "search": filters.search = step.argument
    case "state": filters.status = step.argument
    case "who": filters.who = step.argument
    case "label": filters.labels = [step.argument]
    case "clear": filters = Filters()
    case "hide-all": filters.hidden = projects.map { Filters.projectKey($0.server, $0.id) }.sorted()
    case "refresh": generation += 1
    case "more": if let group = groups.first(where: { !$0.more.isEmpty }) { Task { await list.loadMore(group, servers: model.servers) } }
    case "save-view":
      naming = Naming(name: step.argument)
      keepName()
    case "list":
      print(
        "[\(step.argument)] groups", groups.map { "\($0.tracker.name) \($0.rows.map(\.displayKey)) more \($0.more.count) errors \($0.errors.count)" },
        "| loading", list.loading, "| problems", problems, "| offered", offered.labels, offered.people)
    default: break
    }
  }
}

private struct IssueRow: View {
  let issue: Issue
  let showsScope: Bool
  let machine: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(showsScope ? Keys.display(issue.displayKey, scope: issue.ref.scope) : issue.displayKey).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 2)
        if issue.updatedAt != .distantPast { Ago(issue.updatedAt).lineLimit(1) }
      }.foregroundStyle(.secondary).font(.caption)
      Text(issue.title).font(.headline).lineLimit(2)
      HStack(spacing: 6) {
        StateLabel(state: issue.state)
        if let author = issue.author { Text(author).foregroundStyle(.secondary) }
        if let machine { Text(machine).foregroundStyle(.secondary) }
        Spacer(minLength: 0)
        if !issue.assignees.isEmpty { Faces(people: issue.assignees) }
        if issue.commentCount > 0 {
          Label("\(issue.commentCount)", systemImage: "bubble.left").help("\(issue.commentCount) comments")
            .accessibilityLabel("\(issue.commentCount) comments")
        }
      }.font(.callout).lineLimit(1).labelStyle(CountLabel())
      if !issue.labels.isEmpty {
        HStack(spacing: 8) {
          ForEach(issue.labels.prefix(3), id: \.name) { label in
            HStack(spacing: 3) {
              Circle().fill(IssueColor.of(label.color) ?? .secondary).frame(width: 7, height: 7).accessibilityHidden(true)
              Text(label.name)
            }
          }
          if issue.labels.count > 3 { Text("+\(issue.labels.count - 3)") }
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        .help(issue.labels.map(\.name).joined(separator: ", ")).accessibilityElement(children: .combine)
      }
    }.padding(.vertical, 6).contentShape(.rect)
  }
}

/// Who an issue is assigned to, as small pictures, or their initial where there is none.
private struct Faces: View {
  let people: [Person]

  var body: some View {
    let names = people.map(\.login).joined(separator: ", ")
    HStack(spacing: -4) {
      ForEach(people.prefix(3), id: \.login) { person in
        AsyncImage(url: person.avatar.flatMap(Web.url)) { $0.resizable() } placeholder: {
          Text(person.login.prefix(1).uppercased()).font(.system(size: 9, weight: .semibold))
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
        }
        .frame(width: 16, height: 16).clipShape(.circle)
      }
      if people.count > 3 { Text("+\(people.count - 3)").font(.caption).padding(.leading, 6) }
    }
    .help("Assigned to \(names)").accessibilityElement().accessibilityLabel("Assigned to \(names)")
  }
}

/// A symbol close to its number.
private struct CountLabel: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 3) {
      configuration.icon
      configuration.title
    }
  }
}

struct StateLabel: View {
  let state: IssueState
  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: state.symbol).foregroundStyle(SignalColor(state.isOpen ? .softGreen : state.isDropped ? .gray : .softPurple))
      Text(state.title)
    }
    .accessibilityElement(children: .combine)
  }
}

struct Ago: View {
  let date: Date
  init(_ date: Date) { self.date = date }
  var body: some View {
    Text(date.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
      .help(date.formatted(date: .long, time: .shortened))
  }
}

/// Where a tracker that can't be read is set up.
struct SetUp: View {
  @Environment(AppModel.self) private var model
  let kind: String
  var body: some View {
    if TrackerKind.isStandalone(kind) {
      Button("Connect in T3 Code", action: T3App.open)
    } else {
      Button("Open Source Control Settings") {
        model.settingsPane = "source-control"
        model.destination = .settings
      }
    }
  }
}

struct IssueLinkItems: View {
  @Environment(AppModel.self) private var model
  let url: String
  let key: String
  var body: some View {
    if let link = Web.url(url) {
      Button("Open in Browser", systemImage: "safari") { NSWorkspace.shared.open(link) }
      Button("Copy Link", systemImage: "link") { model.copy(link.absoluteString) }
    }
    Button("Copy Key", systemImage: "number") { model.copy(key) }
  }
}

/// The list beside an open one: as wide as it was dragged, and never so wide the detail goes.
nonisolated enum ListWidth {
  static func shown(_ dragged: Double, in total: Double) -> Double {
    let wanted = dragged == 0 ? min(410, total * 0.44) : dragged
    return max(260, min(wanted, total - 420))
  }
}

/// The line between the two, which drags. A double click puts it back.
private struct SplitHandle: View {
  @Binding var width: Double
  let total: Double
  let isShown: Bool
  @State private var from: Double?

  var body: some View {
    if isShown {
      Divider().overlay {
        Color.clear.frame(width: 9).contentShape(.rect).pointerStyle(.columnResize)
          .gesture(
            DragGesture(coordinateSpace: .global)
              .onChanged { drag in
                let start = from ?? ListWidth.shown(width, in: total)
                from = start
                width = ListWidth.shown(max(1, start + drag.translation.width), in: total)
              }
              .onEnded { _ in from = nil }
          )
          .onTapGesture(count: 2) { width = 0 }
      }
      .accessibilityHidden(true)
    }
  }
}
