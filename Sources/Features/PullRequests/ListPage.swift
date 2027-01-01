import O2Core
import SwiftUI
import T3Kit

private struct Feed: Hashable {
  let machine: String
  let role: String
}

struct PageLoad: Hashable {
  let filters: Filters
  let connections: [String: ObjectIdentifier]
  let generation: Int
  let page: Int

  // Only a press of Load More can advance a cursor.
  func continues(_ previous: PageLoad?) -> Bool {
    guard let previous else { return false }
    return page > previous.page && generation == previous.generation &&
      filters == previous.filters && connections == previous.connections
  }
}

/// A merge read and ready, waiting for a yes.
private struct RowMerge {
  let row: Entry
  let method: String
  let head: JSON?
}

/// A saved view being named: a new one, or `old` renamed.
private struct Naming {
  var name: String
  var old: String?
}

struct ListPage: View {
  @Environment(AppModel.self) private var model
  @State private var choices = ListPage.stored()
  private var filters: Filters {
    get { choices.filters }
    nonmutating set { choices.filters = newValue }
  }
  private var sort: Ordering { choices.sort }
  @State private var entries = [Entry]()
  @State private var selection: Request?
  @State private var issues = [String]()
  @State private var loading = true
  @State private var generation = 0
  @State private var page = 0
  @State private var cursors = [Feed: JSON]()
  @State private var last: PageLoad?
  @State private var options = false
  @State private var hosts = Set<String>()
  @State private var authors = [String]()
  @State private var labels = [String]()
  /// The saved view picked last, and the name being typed for a new or renamed one.
  @State private var viewName = ""
  @State private var naming: Naming?
  @State private var refreshed = Date.now
  @FocusState private var searching: Bool
  @State private var closing: (row: Entry, action: String)?
  @State private var refusal: String?
  /// What each machine's hosts say they can do.
  @State private var actions = [String: [String: Set<String>]]()
  @State private var reading: Request?
  @State private var merging: RowMerge?
  @AppStorage("pullRequests.mergeMethod") private var lastMethod = "merge"
  @AppStorage("pullRequests.savedViews") private var saved = ""

  private var servers: [Server] { model.servers.filter { filters.machine.isEmpty || $0.id == filters.machine } }
  private var load: PageLoad {
    let connections = servers.reduce(into: [String: ObjectIdentifier]()) { $0[$1.id] = $1.connection.map(ObjectIdentifier.init) }
    return PageLoad(filters: filters, connections: connections, generation: generation, page: page)
  }

  /// How wide the list was dragged, or 0 for as it comes.
  @AppStorage("pullRequests.listWidth") private var listWidth = 0.0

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
    .background {
      ForEach(servers) { server in
        Color.clear.task(id: server.connection.map(ObjectIdentifier.init)) {
          await watch(server.connection) { generation += 1 }
        }
      }
    }
    .task(id: load) { await refresh(load) }
    .onChange(of: choices) { _, choices in Self.store(choices) }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in liveRefresh() }
    .task {
      while !Task.isCancelled {
        do { try await Task.sleep(for: LiveRefresh.interval) } catch { return }
        if NSApp.isActive { liveRefresh() }
      }
    }
    .onChange(of: selection) { _, selected in PullRequestsFeature.selected = selected }
    .onDisappear { PullRequestsFeature.selected = nil }
    .onReceive(NotificationCenter.default.publisher(for: .selectRequest)) { event in
      // A studio run can also name one that is not in the list, by its number in the first repository.
      if let number = Int(event.object as? String ?? "") {
        selection = entries.first(where: { $0.id.number == number })?.id ?? entries.first.flatMap {
          Request($0.id.input.adding(["number": .number(Double(number))]), server: $0.id.server)
        }
      } else { selection = entries.first?.id }
    }
    .onReceive(NotificationCenter.default.publisher(for: .listStep)) { event in
      if let step = event.object as? String { studio(step) }
    }
    .onReceive(NotificationCenter.default.publisher(for: .mergeRequest)) { event in
      if let row = entries.first(where: { $0.id.number == event.object as? Int }) { askToMerge(row) }
    }
  }

  private var column: some View {
    VStack(spacing: 0) {
      VStack(spacing: 9) {
        HStack {
          SearchField("Search Pull Requests", text: $choices.filters.search, focus: $searching)
            .onSubmit { open(pasted: filters.search) }
            // Typing an address would open it halfway through, so only one that arrives whole does.
            .onChange(of: filters.search) { old, new in if new.count - old.count > 8 { open(pasted: new) } }
          Button("Filters", systemImage: filters == Filters() ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") { options.toggle() }
            .popover(isPresented: $options) { filterForm }.help("Filters")
          Menu("Sort", systemImage: "arrow.up.arrow.down") {
            Picker("Sort", selection: $choices.sort) { ForEach(Ordering.allCases, id: \.self) { Text($0.rawValue) } }
          }.menuIndicator(.hidden).fixedSize().help("Sort")
          viewsMenu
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
          Picker("State", selection: $choices.filters.state) {
            ForEach(["all","open","closed","merged"], id: \.self) { Text($0.capitalized) }
          }.labelsHidden().fixedSize()
          Spacer(minLength: 0)
          if (loading && !entries.isEmpty) || reading != nil { ProgressView().controlSize(.small) }
          // The count is the first thing to go where the column is narrow.
          if !entries.isEmpty {
            Text("\(entries.count)\(cursors.isEmpty ? "" : "+") shown").foregroundStyle(.secondary).font(.callout).lineLimit(1).fixedSize()
          }
        }
      }.padding(12)
      // The list's own ⌘F, ahead of the menu's Find, which has no text to search here.
      .background { Button("Find") { searching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
      Divider()
      if let refusal {
        HStack {
          Text(refusal).textSelection(.enabled)
          Button("Dismiss") { self.refusal = nil }
        }.font(.callout).padding(10)
      }
      if !issues.isEmpty && !entries.isEmpty {
        DisclosureGroup("Some results are unavailable") {
          ForEach(issues, id: \.self) { Text(naming: $0).textSelection(.enabled) }
          Button("Retry") { generation += 1 }
        }.font(.callout).padding(10)
      }
      if entries.isEmpty {
        empty.frame(maxHeight: .infinity)
      } else {
        let query = filters.input.text("query")
        List(selection: $selection) {
          // Only the view of everyone's is split by how you are involved.
          if filters.involvement == "all" {
            ForEach(["Authored", "Review requested", "Others"], id: \.self) { group in
              let grouped = Entry.ordered(entries.filter { $0.group == group }, by: sort, searching: query)
              if !grouped.isEmpty {
                Section("\(group)  \(grouped.count)") { rows(grouped, query: query) }
              }
            }
          } else {
            rows(Entry.ordered(entries, by: sort, searching: query), query: query)
          }
        }.listStyle(.inset)
      }
      if !cursors.isEmpty {
        Divider()
        Button("Load More") { page += 1 }.disabled(loading).padding(8)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .confirmationDialog("Close Pull Request", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }),
                        titleVisibility: .visible, presenting: closing) { item in
      Button("Close Pull Request", role: .destructive) { act(item.action, on: item.row) }
    } message: { item in Text("\(item.row.id.repository) \(item.row.id.label) · \(item.row.data.text("title"))") }
    .confirmationDialog("Merge pull request?", isPresented: Binding(get: { merging != nil }, set: { if !$0 { merging = nil } }),
                        titleVisibility: .visible, presenting: merging) { item in
      Button("Merge") { act("merge", on: item.row, method: item.method, head: item.head) }
    } message: { item in
      Text("\(Merge.question(number: item.row.id.number, method: item.method))\n\(item.row.data.text("title"))")
    }
  }

  private func rows(_ list: [Entry], query: String) -> some View {
    ForEach(list) { row in
      RequestRow(row: row, machine: servers.count > 1 ? model.server(row.id.server)?.name : nil,
                 elsewhere: row.matchedElsewhere(query))
        .tag(row.id).contextMenu { menu(row) }
    }
  }

  private var hasProjects: Bool { servers.contains { $0.shell.projects.contains { !$0.isArchived } } }

  @ViewBuilder private var empty: some View {
    if loading {
      ProgressView("Loading pull requests…")
    } else if !servers.isEmpty && servers.allSatisfy({ $0.connection != nil }) && !hasProjects {
      ContentUnavailableView {
        Label { Text("No Projects") } icon: { PullRequestIcon(size: 40) }
      } description: {
        Text("Add a project, and the pull requests from its repository appear here.")
      } actions: {
        Button("Add Project…") { model.isAddingProject = true }.disabled(model.localServer == nil)
      }
    } else {
      ContentUnavailableView {
        Label { Text(issues.isEmpty ? "No Pull Requests" : "Couldn’t Load Pull Requests") } icon: { PullRequestIcon(size: 40) }
      } description: {
        if !issues.isEmpty { Text(naming: issues.joined(separator: "\n")).textSelection(.enabled) }
        else if !filters.search.isEmpty { Text("Nothing matches that.") }
      } actions: {
        if filters != Filters() { Button("Clear Filters") { filters = Filters() } }
        // Signing in to a host is set up there.
        if !issues.isEmpty { Button("Open Source Control Settings") { model.settingsPane = "source-control"; model.destination = .settings } }
        Button("Try Again") { generation += 1 }
      }
    }
  }

  // MARK: Saved views

  private var viewsMenu: some View {
    let views = SavedView.list(saved)
    let selected = views.first { $0.name == viewName } ?? views.first { !$0.differs(choices) }
    let modified = selected?.differs(choices) ?? false
    return Menu {
      ForEach(views) { view in
        Toggle(view.name, isOn: Binding(get: { view.name == selected?.name && !modified }, set: { _ in apply(view) }))
      }
      if !views.isEmpty { Divider() }
      Button("Save Current View…") { naming = Naming(name: "") }
      if let selected {
        if modified {
          Button("Update Saved View") {
            saved = SavedView.store(views.map { $0.name == selected.name ? SavedView(name: $0.name, filters: filters, sort: sort) : $0 })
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

  private func apply(_ view: SavedView) {
    viewName = view.name
    choices = ListChoices(filters: view.filters, sort: view.sort ?? sort)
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
      saved = SavedView.store(views + [SavedView(name: name, filters: filters, sort: sort)])
    }
    (viewName, self.naming) = (name, nil)
  }

  private func open(pasted text: String) {
    let projects = servers.flatMap(\.shell.projects).map { (id: $0.id, server: $0.serverId, repository: $0.repository) }
    guard let ref = Request.pasted(text, among: projects) else { return }
    filters.search = ""
    selection = ref
  }

  private func liveRefresh() {
    guard LiveRefresh.due(.now, last: refreshed) else { return }
    generation += 1
  }

  private static func stored() -> ListChoices {
    AppModel.isStudio ? ListChoices() : ListChoices.read(UserDefaults.standard.data(forKey: "pullRequests.list"))
  }

  private static func store(_ choices: ListChoices) {
    if !AppModel.isStudio { UserDefaults.standard.set(choices.data, forKey: "pullRequests.list") }
  }

  private func studio(_ step: String) {
    let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
    let argument = parts.count > 1 ? parts[1] : ""
    switch parts.first {
    case "search": filters.search = argument
    case "state": filters.state = argument
    case "involvement": filters.involvement = argument
    case "save-view": naming = Naming(name: argument); keepName()
    case "name-view": naming = Naming(name: argument)
    case "filters": options = true
    case "list":
      print("[\(argument)]", entries.map { "#\($0.id.number) \(RowStatus($0.data)?.text ?? "-")" }.joined(separator: " | "),
            "| search", filters.search, "| selected", selection?.number ?? 0, "| views", SavedView.list(saved).map(\.name), "| problems", issues)
    default: break
    }
  }

  /// T3's quick actions for a row.
  @ViewBuilder private func menu(_ row: Entry) -> some View {
    // The panel on the right holds several at once, in tabs.
    Button("Open in Side Panel", systemImage: "sidebar.right") { model.show(row.id.panel) }
    Divider()
    let offered = Merge.quickActions(row.data, host: row.id.host, reported: actions[row.id.server] ?? [:])
    if offered.contains("merge") {
      // A stack is merged from the pull request, where its layers can be seen.
      if row.data["stack"]?.isNull == false { Button("Open to Merge Stack") { selection = row.id } }
      else { Button("Merge…") { askToMerge(row) }.disabled(reading != nil) }
    }
    if offered.contains("ready") { Button("Ready for Review") { act("ready", on: row) } }
    if offered.contains("close") { Button("Close Pull Request…") { closing = (row, "close") } }
    if offered.contains("reopen") { Button("Reopen Pull Request") { act("reopen", on: row) } }
    if !offered.isEmpty { Divider() }
    RequestLinks(ref: row.id, data: row.data)
  }

  /// A row says too little to merge from, so the pull request is read before anything is asked.
  private func askToMerge(_ row: Entry) {
    guard let connection = model.server(row.id.server)?.connection else { refusal = "This machine is offline."; return }
    reading = row.id
    Task {
      defer { reading = nil }
      do {
        let detail = try await PullRequestsFeature.read("detail", row.id.input, from: connection)
        let access = Permissions(detail: detail)
        let stack = access.host.has("stackActions")
          ? try await PullRequestsFeature.read("stack", row.id.input, from: connection) : .null
        if let reason = Merge.refusal(detail, stack: stack) { refusal = "\(row.id.label): \(reason)"; return }
        let settings = try? await connection.call("server.getSettings")
        let method = Merge.method(access.merges, project: settings.flatMap { Merge.projectDefault($0, project: row.id.project) },
                                  last: lastMethod)
        refusal = nil
        merging = RowMerge(row: row, method: method, head: detail["headSha"])
      } catch { refusal = Permissions.failure("merge", explain(error)) }
    }
  }

  private func act(_ action: String, on row: Entry, method: String? = nil, head: JSON? = nil) {
    guard let connection = model.server(row.id.server)?.connection else { refusal = "This machine is offline."; return }
    let request = Change.action(action, method).request(row.id, head: head)
    Task {
      do {
        _ = try await connection.call(request.method, request.input, limit: .seconds(60))
        refusal = nil
        generation += 1
      } catch { refusal = Permissions.failure(action, explain(error)) }
    }
  }

  private var involvement: some View {
    Picker("Involvement", selection: $choices.filters.involvement) {
      ForEach(["all","reviewing","authored"], id: \.self) { Text($0.capitalized) }
    }.labelsHidden()
  }

  private var filterForm: some View {
    Form {
      Picker("Machine", selection: $choices.filters.machine) {
        Text("All Machines").tag("")
        ForEach(model.servers) { Text($0.name).tag($0.id) }
      }.onChange(of: filters.machine) { filters.project = "" }
      Picker("Project", selection: $choices.filters.project) {
        Text("All Projects").tag("")
        ForEach(servers) { server in
          ForEach(server.shell.projects.filter { !$0.isArchived }) { project in
            Text(servers.count > 1 ? "\(project.title) · \(server.name)" : project.title).tag(project.id)
          }
        }
      }
      if hosts.count > 1 || !filters.host.isEmpty {
        Picker("Host", selection: $choices.filters.host) {
          Text("All Hosts").tag("")
          ForEach(hosts.sorted(), id: \.self) { Text($0).tag($0) }
        }
      }
      Picker("Drafts", selection: $choices.filters.draft) {
        Text("Include").tag("")
        Text("Only Drafts").tag("only")
        Text("Hide Drafts").tag("hide")
      }
      Picker("Review", selection: $choices.filters.review) {
        Text("Any").tag("")
        ForEach(["approved","changes-requested","review-required","none"], id: \.self) { Text($0.human).tag($0) }
      }
      Picker("Checks", selection: $choices.filters.checks) {
        Text("Any").tag("")
        Text("Passing").tag("passing")
        Text("Failing").tag("failing")
      }
      Picker("Author", selection: $choices.filters.author) {
        Text("Anyone").tag("")
        Text("Me").tag("@me")
        ForEach(Set(authors + [filters.author]).subtracting(["", "@me"]).sorted(), id: \.self) { Text($0).tag($0) }
      }
      LabeledContent("Labels") {
        let chosen = Set(filters.labels.split(separator: ",").map(String.init))
        Menu(chosen.isEmpty ? "Any" : chosen.sorted().joined(separator: ", ")) {
          ForEach(Set(labels).union(chosen).sorted(), id: \.self) { label in
            Toggle(label, isOn: Binding(get: { chosen.contains(label) }, set: { on in
              filters.labels = (on ? chosen.union([label]) : chosen.subtracting([label])).sorted().joined(separator: ",")
            }))
          }
        }
      }
      HStack {
        Spacer()
        Button("Clear Filters") { filters = Filters() }
        Button("Done") { options = false }.keyboardShortcut(.defaultAction)
      }
    }.padding(20).frame(width: 340).task(id: filters.project) { await loadOptions() }
  }

  /// The authors and labels there are to choose from.
  private func loadOptions() async {
    var found = (authors: Set<String>(), labels: Set<String>())
    for server in servers where filters.project.isEmpty || server.project(filters.project) != nil {
      guard let connection = server.connection else { continue }
      for kind in ["authors", "labels"] {
        let input: JSON = ["kind": JSON(kind)]
        guard let result = try? await PullRequestsFeature.read(
          "filterOptions", input.adding(["projectId": filters.project.isEmpty ? .null : JSON(filters.project)]), from: connection)
        else { continue }
        found.authors.formUnion(result.items("authors").map { $0.text("login") })
        found.labels.formUnion(result.items("labels").map { $0.text("name") })
      }
    }
    if Task.isCancelled { return }
    authors = found.authors.sorted()
    labels = found.labels.sorted()
  }

  private func refresh(_ key: PageLoad) async {
    let more = key.continues(last) && !cursors.isEmpty
    if last?.filters != key.filters { entries = []; cursors = [:]; issues = [] }
    refreshed = .now
    last = key
    loading = true
    defer { if !Task.isCancelled { loading = false } }
    do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
    var next = more ? entries : []
    var pages = more ? cursors : [:]
    var errors = Set<String>()
    let input = key.filters.input
    let roles = filters.involvement == "all" && input["query"] == nil ? ["authored","reviewing","all"] : [filters.involvement]
    var feeds = [Feed: Connection]()
    for server in servers where filters.project.isEmpty || server.project(filters.project) != nil {
      guard let connection = server.connection else {
        errors.insert("\(server.name) is offline.")
        if !more { next += entries.filter { $0.id.server == server.id } }
        continue
      }
      for role in roles {
        let feed = Feed(machine: server.id, role: role)
        if !more || cursors[feed] != nil { feeds[feed] = connection }
      }
    }
    await withTaskGroup(of: Answer<Feed>.self) { group in
      for (feed, connection) in feeds {
        let payload = input.adding(["involvement": JSON(feed.role), "cursors": more ? cursors[feed] ?? .null : .null])
        group.addTask {
          do { return Answer(key: feed, result: try await PullRequestsFeature.read("list", payload, from: connection)) }
          catch { return Answer(key: feed, error: explain(error)) }
        }
      }
      for await answer in group {
        let (feed, error) = (answer.key, answer.error)
        guard !Task.isCancelled else { return }
        guard let result = answer.result else {
          errors.insert("\(model.server(feed.machine)?.name ?? "Machine") · \(error ?? "Couldn’t load pull requests.")")
          if !more { next += entries.filter { $0.id.server == feed.machine } }
          continue
        }
        pages[feed] = result["nextCursors"]?.object?.isEmpty == false ? result["nextCursors"] : nil
        hosts.formUnion(result.items("providers").map { $0.text("host") })
        actions[feed.machine, default: [:]].merge(Merge.hostActions(result.items("providers"))) { $1 }
        for issue in result.items("errors") { errors.insert("\(issue.text("projectTitle")) · \(issue.text("message"))") }
        for provider in result.items("providers") where !provider.has("configured") && !provider.text("detail").isEmpty {
          errors.insert(provider.text("detail"))
        }
        next += result.items("entries").compactMap { Entry($0, server: feed.machine, viewers: result["viewers"], role: feed.role) }
      }
    }
    guard !Task.isCancelled else { return }
    next = Entry.merged(next, machines: servers.map(\.id))
    entries = next
    issues = errors.sorted()
    cursors = pages
    for server in servers {
      guard let connection = server.connection else { continue }
      let refs = next.filter { !$0.measured && $0.id.server == server.id }.map(\.id.input)
      for start in stride(from: 0, to: refs.count, by: 500) {
        let payload: JSON = ["refs": .array(Array(refs.dropFirst(start).prefix(500)))]
        guard !Task.isCancelled else { return }
        guard let result = try? await PullRequestsFeature.read("listStats", payload, from: connection) else { continue }
        guard !Task.isCancelled else { return }
        var stats = [Request: JSON]()
        for item in result.items("stats") { if let ref = Request(item, server: server.id) { stats[ref] = item } }
        for i in next.indices {
          if let stat = stats[next[i].id] {
            next[i].added = stat["additions"]?.int ?? 0
            next[i].removed = stat["deletions"]?.int ?? 0
            next[i].measured = true
          }
        }
        entries = next
      }
    }
  }
}

/// What one of several calls at once came back with. Never a tuple: see AGENTS.md.
struct Answer<Key: Sendable>: Sendable {
  let key: Key
  var result: JSON?
  var error: String?
}

private struct RequestRow: View {
  let row: Entry
  let machine: String?
  let elsewhere: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text("\(row.id.repository) \(row.id.label)").lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 2)
        if row.updated != .distantPast { Ago(row.updated).lineLimit(1) }
      }.foregroundStyle(.secondary).font(.caption)
      Text(row.data.text("title")).font(.headline).lineLimit(2)
      HStack(spacing: 6) {
        if let status = RowStatus(row.data) {
          Label { Text(status.text).lineLimit(1) } icon: { Image(systemName: status.symbol).foregroundStyle(status.tone.style) }
            .labelStyle(CloseLabel()).layoutPriority(1)
        } else {
          Text(row.data.stateLabel)
        }
        if let author = row.data["author"]?["login"]?.string { Text(author).foregroundStyle(.secondary) }
        if let machine { Text(machine).foregroundStyle(.secondary) }
        Spacer(minLength: 0)
        if let stack = row.data["stack"], let position = stack["position"]?.int { Text("\(position)/\(stack["size"]?.int ?? 0)").help("Stack position") }
        if row.measured { Counts(added: row.added, removed: row.removed).fixedSize() }
      }.font(.callout).lineLimit(1)
      let labels = row.data.items("labels")
      if elsewhere || !labels.isEmpty {
        HStack(spacing: 8) {
          if elsewhere {
            Label("matched in the description", systemImage: "magnifyingglass").labelStyle(CloseLabel())
          }
          LabelNames(labels: labels)
        }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }.padding(.vertical, 6).contentShape(.rect)
  }
}

/// A symbol close to its words.
struct CloseLabel: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 3) {
      configuration.icon
      configuration.title
    }
  }
}

/// The first three labels, each with its color as a dot, and how many more there are.
struct LabelNames: View {
  let labels: [JSON]
  var limit = 3

  var body: some View {
    if !labels.isEmpty {
      HStack(spacing: 8) {
        ForEach(labels.prefix(limit), id: \.self) { label in
          HStack(spacing: 3) {
            Circle().fill(Color(hex: label.text("color")) ?? .secondary).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(label.text("name"))
          }
        }
        if labels.count > limit { Text("+\(labels.count - limit)") }
      }.help(labels.map { $0.text("name") }.joined(separator: ", ")).accessibilityElement(children: .combine)
    }
  }
}

extension Color {
  /// A host's label color, six hex digits with or without the sign.
  init?(hex: String) {
    let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
    self.init(red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
  }
}

extension RowStatus.Tone {
  var style: AnyShapeStyle {
    switch self {
    case .plain: AnyShapeStyle(.secondary)
    case .good: AnyShapeStyle(SignalColor(.green))
    case .warning: AnyShapeStyle(SignalColor(.orange))
    case .bad: AnyShapeStyle(SignalColor(.red))
    }
  }
}

struct StatusMark: View {
  let state: String
  var body: some View {
    Group {
      switch state {
      case "approved": Image(systemName: "person.crop.circle.badge.checkmark").foregroundStyle(SignalColor(.green))
      case "review-required": Image(systemName: "person.crop.circle.badge.clock")
      case "changes-requested": Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(SignalColor(.orange))
      case "pending", "action-required": Image(systemName: "clock").foregroundStyle(SignalColor(.orange))
      case "passing", "success": Image(systemName: "checkmark.circle").foregroundStyle(SignalColor(.green))
      case "failure", "failing": Image(systemName: "xmark.circle").foregroundStyle(SignalColor(.red))
      case "": EmptyView()
      default: Image(systemName: "minus.circle").foregroundStyle(.secondary)
      }
    }.help(state.human).accessibilityLabel(state.human)
  }
}

extension String {
  var human: String { replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").capitalized }
}

func watch(_ connection: Connection?, refresh: @escaping () -> Void) async {
  guard let connection else { return }
  var first = true
  try? await connection.stream("pullRequests.subscribeRefreshes", ["scoped": true]) { _ in
    if !first { refresh() }
    first = false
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
