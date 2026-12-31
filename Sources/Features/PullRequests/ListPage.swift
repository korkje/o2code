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

struct ListPage: View {
  @Environment(AppModel.self) private var model
  @State private var filters = Filters()
  @State private var sort = Ordering.ready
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
  @State private var name = ""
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

  var body: some View {
    GeometryReader { proxy in
      HStack(spacing: 0) {
        if selection == nil || proxy.size.width >= 760 {
          column.frame(maxWidth: selection == nil ? .infinity : min(410, proxy.size.width * 0.44))
        }
        if let selection {
          Divider()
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
    .onReceive(NotificationCenter.default.publisher(for: .mergeRequest)) { event in
      if let row = entries.first(where: { $0.id.number == event.object as? Int }) { askToMerge(row) }
    }
  }

  private var column: some View {
    VStack(spacing: 0) {
      VStack(spacing: 9) {
        HStack {
          TextField("Search pull requests", text: $filters.search)
            .textFieldStyle(.roundedBorder).accessibilityLabel("Search pull requests")
          Button("Filters", systemImage: filters == Filters() ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") { options.toggle() }
            .popover(isPresented: $options) { filterForm }
          Menu("Sort", systemImage: "arrow.up.arrow.down") {
            Picker("Sort", selection: $sort) { ForEach(Ordering.allCases, id: \.self) { Text($0.rawValue) } }
          }.menuIndicator(.hidden).fixedSize()
          Button("Refresh", systemImage: "arrow.clockwise") { generation += 1 }.keyboardShortcut("r")
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless)
        ViewThatFits(in: .horizontal) {
          involvement.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
          involvement.pickerStyle(.menu)
        }
        HStack {
          Picker("State", selection: $filters.state) {
            ForEach(["all","open","closed","merged"], id: \.self) { Text($0.capitalized) }
          }.labelsHidden().fixedSize()
          Spacer()
          if (loading && !entries.isEmpty) || reading != nil { ProgressView().controlSize(.small) }
          if !loading || !entries.isEmpty {
            Text("\(entries.count)\(cursors.isEmpty ? "" : "+") shown").foregroundStyle(.secondary).font(.callout)
          }
        }
      }.padding(12)
      Divider()
      if let refusal {
        HStack {
          Text(refusal).textSelection(.enabled)
          Button("Dismiss") { self.refusal = nil }
        }.font(.callout).padding(10)
      }
      if !issues.isEmpty && !entries.isEmpty {
        DisclosureGroup("Some results are unavailable") {
          ForEach(issues, id: \.self) { Text($0).textSelection(.enabled) }
          Button("Retry") { generation += 1 }
        }.font(.callout).padding(10)
      }
      if entries.isEmpty {
        if loading { ProgressView("Loading pull requests…").frame(maxHeight: .infinity) }
        else {
          ContentUnavailableView {
            Label(issues.isEmpty ? "No Pull Requests" : "Couldn’t Load Pull Requests", systemImage: "arrow.triangle.pull")
          } description: {
            if !issues.isEmpty { Text(issues.joined(separator: "\n")).textSelection(.enabled) }
          } actions: {
            if filters != Filters() { Button("Clear Filters") { filters = Filters() } }
            Button("Try Again") { generation += 1 }
          }.frame(maxHeight: .infinity)
        }
      } else {
        let query = filters.input.text("query")
        List(selection: $selection) {
          ForEach(["Authored", "Review requested", "Others"], id: \.self) { group in
            let rows = Entry.ordered(entries.filter { $0.group == group }, by: sort, searching: query)
            if !rows.isEmpty {
              Section("\(group)  \(rows.count)") {
                ForEach(rows) { row in
                  RequestRow(row: row, machine: servers.count > 1 ? model.server(row.id.server)?.name : nil)
                    .tag(row.id).contextMenu { menu(row) }
                }
              }
            }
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

  /// T3's quick actions for a row.
  @ViewBuilder private func menu(_ row: Entry) -> some View {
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
        let found = try await connection.call("pullRequests.detail", row.id.input, limit: .seconds(60))
        let detail = found.laid(under: PullRequestsFeature.fakes["detail"] ?? .null)
        let access = Permissions(detail: detail)
        let stack = access.host.has("stackActions")
          ? try await connection.call("pullRequests.stack", row.id.input, limit: .seconds(60)) : .null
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
    Picker("Involvement", selection: $filters.involvement) {
      ForEach(["all","reviewing","authored"], id: \.self) { Text($0.capitalized) }
    }.labelsHidden()
  }

  private var filterForm: some View {
    Form {
      let views = SavedView.list(saved)
      if !views.isEmpty {
        Picker("Saved View", selection: Binding(
          get: { views.first { $0.filters == filters }?.name ?? "" },
          set: { name in if let view = views.first(where: { $0.name == name }) { filters = view.filters } })) {
          Text("None").tag("")
          ForEach(views) { Text($0.name).tag($0.name) }
        }
      }
      Picker("Machine", selection: $filters.machine) {
        Text("All Machines").tag("")
        ForEach(model.servers) { Text($0.name).tag($0.id) }
      }.onChange(of: filters.machine) { filters.project = "" }
      Picker("Project", selection: $filters.project) {
        Text("All Projects").tag("")
        ForEach(servers) { server in
          ForEach(server.shell.projects.filter { !$0.isArchived }) { project in
            Text(servers.count > 1 ? "\(project.title) · \(server.name)" : project.title).tag(project.id)
          }
        }
      }
      if hosts.count > 1 || !filters.host.isEmpty {
        Picker("Host", selection: $filters.host) {
          Text("All Hosts").tag("")
          ForEach(hosts.sorted(), id: \.self) { Text($0).tag($0) }
        }
      }
      Picker("Drafts", selection: $filters.draft) {
        Text("Include").tag("")
        Text("Only Drafts").tag("only")
        Text("Hide Drafts").tag("hide")
      }
      Picker("Review", selection: $filters.review) {
        Text("Any").tag("")
        ForEach(["approved","changes-requested","review-required","none"], id: \.self) { Text($0.human).tag($0) }
      }
      Picker("Checks", selection: $filters.checks) {
        Text("Any").tag("")
        Text("Passing").tag("passing")
        Text("Failing").tag("failing")
      }
      Picker("Author", selection: $filters.author) {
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
      LabeledContent("Save as View") {
        HStack {
          TextField("View name", text: $name).labelsHidden()
          Button("Save") {
            let title = name.trimmingCharacters(in: .whitespaces)
            saved = SavedView.store(views.filter { $0.name != title } + [SavedView(name: title, filters: filters)])
            name = ""
          }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || filters == Filters())
        }
      }
      HStack {
        if let view = views.first(where: { $0.filters == filters }) {
          Button("Delete View") { saved = SavedView.store(views.filter { $0 != view }) }
        }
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
        guard let result = try? await connection.call(
          "pullRequests.filterOptions", input.adding(["projectId": filters.project.isEmpty ? .null : JSON(filters.project)]), limit: .seconds(60))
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
          do { return Answer(key: feed, result: try await connection.call("pullRequests.list", payload, limit: .seconds(60))) }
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
        guard let result = try? await connection.call("pullRequests.listStats", payload, limit: .seconds(60)) else { continue }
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
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text("\(row.id.repository) \(row.id.label)").lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 2)
        if row.updated != .distantPast { Ago(row.updated).lineLimit(1) }
      }.foregroundStyle(.secondary).font(.caption)
      Text(row.data.text("title")).font(.headline).lineLimit(2)
      if !row.data.text("headBranch").isEmpty {
        Text("\(row.data.text("headBranch")) → \(row.data.text("baseBranch"))").font(.caption.monospaced())
          .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      }
      HStack(spacing: 6) {
        Text(row.data.stateLabel)
        if let author = row.data["author"]?["login"]?.string { Text(author).foregroundStyle(.secondary) }
        if let machine { Text(machine).foregroundStyle(.secondary) }
        Spacer(minLength: 0)
        if let stack = row.data["stack"], let position = stack["position"]?.int { Text("\(position)/\(stack["size"]?.int ?? 0)").help("Stack position") }
        if row.data.text("mergeability") == "conflicting" { Image(systemName: "exclamationmark.triangle").help("Conflicts") }
        StatusMark(state: row.data.text("reviewDecision"))
        StatusMark(state: row.data.text("checksState"))
        if row.measured { Counts(added: row.added, removed: row.removed) }
      }.font(.callout).lineLimit(1)
    }.padding(.vertical, 6).contentShape(.rect)
  }
}

struct StatusMark: View {
  let state: String
  var body: some View {
    Group {
      switch state {
      case "approved": Image(systemName: "person.crop.circle.badge.checkmark").foregroundStyle(.green)
      case "review-required": Image(systemName: "person.crop.circle.badge.clock")
      case "changes-requested": Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange)
      case "pending", "action-required": Image(systemName: "clock").foregroundStyle(.orange)
      case "passing", "success": Image(systemName: "checkmark.circle").foregroundStyle(.green)
      case "failure", "failing": Image(systemName: "xmark.circle").foregroundStyle(.red)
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
