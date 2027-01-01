import O2Core
import SwiftUI
import T3Kit

enum Tab: String, CaseIterable {
  case summary = "Summary", guide = "Guide", timeline = "Timeline", files = "Code", commits = "Commits", artifacts = "Artifacts"
}

/// What the box under the page is writing.
enum Writing: Equatable { case comment, review }

/// What is being picked in a popover on the summary.
enum Picking { case labels, reviewers }

enum Editor: Identifiable {
  case edit
  case rewrite(JSON)

  var id: String {
    switch self {
    case .edit: "Edit Pull Request"
    case .rewrite: "Edit Comment"
    }
  }
}

@Observable final class Review {
  let ref: Request
  var server: Server?
  var data: JSON = .null
  var activity: JSON = .null
  var stack: JSON = .null
  var stackUnread = true
  var guide: JSON = .null
  /// Changed lines by kind of file, where the server can tell them.
  var breakdown: JSON = .null
  var linked: [JSON] = []
  /// Kept apart from the view, which is made anew when the panel moves over the thread in a narrow window.
  var tab = Tab.summary { didSet { Self.places[ref] = (tab, path) } }
  private static var places: [Request: (tab: Tab, path: String?)] = [:]
  var editor: Editor?
  var picking: Picking?
  /// The box under the page, and what is written in it, which closing it does not discard.
  var writing: Writing?
  var message = "" { didSet { saveDrafts() } }
  var verdict = "comment"
  var problem: String?
  /// Something the person asked for that did not happen; reloading would not repeat it.
  var refusal: String?
  var activityError: String?
  var extraErrors = [String]()
  var saving = false
  var loading = false
  var revision = 0
  var newer = false
  var preparing = false
  var guidesEnabled = false
  var pending: Pending?
  var commit: String?
  var artifacts = ArtifactPlace()
  var path: String? { didSet { Self.places[ref] = (tab, path) } }
  var drafts = [JSON]()
  /// The line comment being written, and the replies that are open, by thread.
  var composing: Composing? { didSet { saveDrafts() } }
  var replies = [String: String]() { didSet { saveDrafts() } }
  /// Conversations opened or closed by hand, and long comments shown whole.
  var expanded = [String: Bool]()
  var unclipped = Set<String>()
  /// Files opened or folded by hand.
  var opened = [String: Bool]()
  /// Grows when a file is asked for, and the last one the page has brought into view.
  var reveal = 0
  @ObservationIgnored var revealed = 0
  /// The conversation last jumped to, and the jump still to be made.
  var focus: String?
  var jump: (thread: String, number: Int)?
  private var jumps = 0
  /// A merge method picked here, and the project's own.
  var chosenMethod: String?
  var projectMethod: String?
  /// Summary sections the person has opened or closed; T3 starts with the checks closed.
  var folded: Set<String> = ["Checks"]
  var permissions: Permissions { Permissions(detail: data) }
  var connection: Connection? { server?.connection }

  init(_ ref: Request) {
    self.ref = ref
    if let saved = Self.saved[ref] {
      (drafts, replies, composing, message) = (saved.comments, saved.replies, saved.composing, saved.message)
    }
    if let place = Self.places[ref] { (tab, path) = place }
  }

  // Switching tabs or selecting another request must not silently discard what was written.
  private struct Saved { let head: JSON?; let comments: [JSON]; let replies: [String: String]; let composing: Composing?; let message: String }
  private static var saved = [Request: Saved]()
  func saveDrafts() {
    // Line comments belong to one commit; a reply does not.
    let head = drafts.isEmpty && composing?.text.isEmpty != false ? nil : Self.saved[ref]?.head ?? data["headSha"]
    Self.saved[ref] = drafts.isEmpty && replies.isEmpty && composing == nil && message.isEmpty ? nil
      : Saved(head: head, comments: drafts, replies: replies, composing: composing, message: message)
  }

  /// Line comments and one being written would be lost with the commit they are on.
  var hasLineComments: Bool { !drafts.isEmpty || composing?.text.isEmpty == false }

  /// Line comments wait, or something is written for a review.
  var startedReview: Bool { !drafts.isEmpty || verdictPicked && !message.isEmpty }
  private var verdictPicked: Bool { writing == .review }

  func write(_ kind: Writing) {
    writing = kind
    if kind == .review, !permissions.verdicts.contains(verdict) { verdict = permissions.verdicts.first ?? "comment" }
  }

  /// A quoted comment joins what is already written.
  func quote(_ text: String) {
    let quoted = text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n") + "\n\n"
    message = message.isEmpty ? quoted : message + "\n\n" + quoted
    writing = .comment
  }

  var viewerReview: ViewerReview? {
    // Without the whole history an approval could read as missing, or an old one as current.
    guard !activity.isNull, !data.has("commentsTruncated") || data["currentApprovers"] != nil else { return nil }
    let verdicts = Activity.reviewers(activity: activity, requested: []).map { ($0.login, $0.state, $0.outdated) }
    return ViewerReview.of(data, canApprove: permissions.verdicts.contains("approve"), verdicts: verdicts)
  }

  /// The conversations on lines; those on the whole pull request have none.
  var threads: [JSON] { activity.items("reviewThreads") }

  /// The diff rows that have something under them.
  func slots(_ file: Patch) -> [Int] {
    guard commit == nil else { return [] }
    var rows = Set(threads.compactMap { file.row(of: $0) })
    rows.formUnion(drafts.compactMap { file.row(ofDraft: $0) })
    if let composing, let row = file.row(ofDraft: composing.draft) { rows.insert(row) }
    return rows.sorted()
  }

  /// Opens the diff at a conversation.
  func showThread(_ thread: JSON) {
    jumps += 1
    let id = thread.text("id")
    (focus, expanded[id]) = (id, true)
    showFile(thread["path"]?.string)
    jump = (id, jumps)
  }

  func compose(_ file: Patch, _ selection: ClosedRange<Int>) {
    guard let draft = file.draft(selection, range: permissions.host["review"]?.has("rangeComment") == true) else { return }
    let rows = selection.filter { file.lines.indices.contains($0) && file.lines[$0].position != nil }
    guard let first = rows.first, let last = rows.last else { return }
    func number(_ row: Int) -> String { "L\(file.lines[row].after ?? file.lines[row].before ?? 0)" }
    // Words already written move to the lines picked now.
    composing = Composing(draft: draft, text: composing?.text ?? "", lines: first...last,
                          range: first == last ? number(first) : "\(number(first)) to \(number(last))",
                          diff: rows.map { file.lines[$0].text }.joined(separator: "\n"))
  }

  func keepComposed() {
    guard let composing else { return }
    let draft = composing.draft.adding(["body": JSON(composing.text)])
    if let index = composing.replaces, drafts.indices.contains(index) { drafts[index] = draft } else { drafts.append(draft) }
    self.composing = nil
    saveDrafts()
  }

  func discardDraft(_ index: Int) {
    guard drafts.indices.contains(index) else { return }
    drafts.remove(at: index)
    if composing?.replaces == index { composing = nil }
    saveDrafts()
  }

  func load() async {
    guard let connection else { return }
    loading = true
    defer { if !Task.isCancelled { loading = false } }
    do {
      let detail = try await PullRequestsFeature.read("detail", ref.input, from: connection)
      try Task.checkCancellation()
      if let head = Self.saved[ref]?.head ?? data["headSha"], head != detail["headSha"] {
        newer = true
        if !data.isNull { return }
      }
      data = detail
      problem = nil
      extraErrors = []
      var methods = ["activity", "reviewGuide", "linkedThreads", "changeBreakdown"]
      if permissions.host.has("stacks") { methods.append("stack") }
      if let settings = try? await connection.call("server.getSettings") {
        guidesEnabled = settings.has("reviewGuidesEnabled")
        projectMethod = Merge.projectDefault(settings, project: ref.project)
      }
      await withTaskGroup(of: Answer<String>.self) { group in
        for method in methods {
          group.addTask { [ref] in
            do { return Answer(key: method, result: try await PullRequestsFeature.read(method, ref.input, from: connection)) }
            catch { return Answer(key: method, error: explain(error)) }
          }
        }
        for await answer in group {
          let (method, result, error) = (answer.key, answer.result ?? .null, answer.error)
          if Task.isCancelled { return }
          // An older server has no breakdown, which is no news to anyone.
          if let error, method != "activity" { if method != "changeBreakdown" { extraErrors.append(error) }; continue }
          switch method {
          case "activity": activity = result; activityError = error
          case "stack": stack = result; stackUnread = false
          case "reviewGuide": guide = result
          case "linkedThreads": linked = result.items("threads")
          case "changeBreakdown": breakdown = result
          default: break
          }
        }
      }
    } catch { if !Task.isCancelled { problem = explain(error) } }
  }

  func send(_ change: Change) async throws {
    guard let connection, !saving else { throw ConnectionError.closed("Check your connection and try again.") }
    saving = true
    defer { saving = false }
    let request = change.request(ref, head: data["headSha"])
    _ = try await connection.call(request.method, request.input, limit: .seconds(60))
    if case .review = change { drafts = []; saveDrafts() }
    revision += 1
  }

  func perform(_ change: Change) {
    Task {
      do {
        try await send(change)
        refusal = nil
      } catch {
        if case .stack(_, let action, _) = change {
          let name = ["merge": "merge-stack", "enable-auto-merge": "auto-merge-stack", "update-branch": "rebase-stack"][action] ?? action
          refusal = Permissions.failure(name, explain(error))
          revision += 1
          return
        }
        if case .resolve = change { return refusal = "The conversation could not be updated. \(explain(error))" }
        guard case .action(let action, _) = change else { return refusal = explain(error) }
        refusal = Permissions.failure(action, explain(error))
        // A refused merge usually means new commits, so look at what the host has now.
        if action == "merge" || action == "enable-auto-merge" { revision += 1 }
      }
    }
  }

  func writeGuide() {
    if guide["guide"]?.object == nil { tab = .guide }
    perform(.writeGuide)
  }

  /// The merge method a button here would use.
  func method(_ last: String) -> String {
    Merge.method(permissions.merges, current: chosenMethod, project: projectMethod, last: last)
  }

  func showFile(_ name: String?, commit: String? = nil) {
    self.commit = commit
    path = name
    if name != nil { reveal += 1 }
    tab = .files
  }

  /// The diff of one commit, or of them all.
  func showCommit(_ commit: String?) {
    (self.commit, path, jump, focus) = (commit, nil, nil, nil)
  }
}

struct Detail: View {
  @Environment(AppModel.self) private var model
  @State private var review: Review
  var dismiss: (() -> Void)?
  @State private var discard = false
  @State private var showsChecks = false
  @State private var armedWorkflows = false

  init(ref: Request, dismiss: (() -> Void)? = nil) {
    _review = State(initialValue: Review(ref))
    self.dismiss = dismiss
  }

  private var data: JSON { review.data }
  private var server: Server? { model.server(review.ref.server) }
  private var permissions: Permissions { review.permissions }
  private var tabs: [Tab] {
    Tab.allCases.filter { tab in
      switch tab {
      case .files: permissions.host.has("diff")
      case .guide:
        review.guidesEnabled && permissions.host.has("diff") || review.guide["guide"]?.object != nil
          || review.guide["run"]?.object != nil || review.tab == .guide
      case .artifacts: Artifact.page(data) != nil
      default: true
      }
    }
  }

  var body: some View {
    @Bindable var review = review
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        if let dismiss {
          Button("Back to List", systemImage: "chevron.left", action: dismiss).labelStyle(.iconOnly)
        }
        Text("\(review.ref.repository) \(review.ref.label)").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        Spacer()
        if (review.loading && !data.isNull) || review.saving { ProgressView().controlSize(.small) }
        Button("Refresh", systemImage: "arrow.clockwise") { review.revision += 1 }.labelStyle(.iconOnly)
        if !data.isNull {
          Menu("Actions", systemImage: "ellipsis") { ActionsMenu() }
            .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
        }
      }.buttonStyle(.borderless).padding(12)
      if server?.connection == nil { notice("This machine is offline.") }
      if let problem = review.problem { notice(problem) }
      if let refusal = review.refusal {
        HStack {
          Text(refusal).textSelection(.enabled)
          Button("Dismiss") { review.refusal = nil }
        }.font(.callout).padding(10)
      }
      if review.preparing {
        HStack {
          ProgressView().controlSize(.small)
          Text("Preparing the checkout…")
        }.font(.callout).padding(.horizontal, 12).padding(.bottom, 8)
      }
      if review.newer {
        HStack {
          Text("New commits are available.")
          Button("Load New Commits") {
            if !review.hasLineComments { reload() } else { discard = true }
          }
        }.padding(10)
      }
      if data.isNull {
        if review.loading { ProgressView("Loading pull request…").frame(maxHeight: .infinity) }
        else { Spacer() }
      } else {
        Text(data.text("title")).font(.title3.bold()).lineLimit(3).textSelection(.enabled).padding(.horizontal, 12)
        HStack {
          Text(data.stateLabel).fontWeight(.medium)
          Counts(added: data["additions"]?.int ?? 0, removed: data["deletions"]?.int ?? 0).fixedSize()
          if let state = permissions.checksState {
            Button { showsChecks = true } label: {
              HStack(spacing: 4) {
                StatusMark(state: state)
                Text(Activity.describe(checks: data.items("checks"))).foregroundStyle(.secondary).lineLimit(1)
              }.contentShape(.rect)
            }
              .buttonStyle(.plain)
              .help("Checks: \(Activity.describe(checks: data.items("checks")))")
              .accessibilityLabel("Checks: \(Activity.describe(checks: data.items("checks")))")
              .popover(isPresented: $showsChecks, arrowEdge: .bottom) {
                ChecksList { showsChecks = false }.environment(review).environment(model)
              }
          }
          Spacer(minLength: 0)
        }.font(.callout).padding(.horizontal, 12).padding(.top, 6)
        // One row where it fits, else the checking out goes above the reviewing.
        ViewThatFits(in: .horizontal) {
          HStack {
            checkout
            Spacer()
            reviewing
          }
          VStack(alignment: .leading) {
            HStack { checkout }
            HStack { reviewing }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(12).controlSize(.small)
        ViewThatFits(in: .horizontal) {
          picker.pickerStyle(.segmented).fixedSize()
          picker.pickerStyle(.menu)
        }.frame(maxWidth: .infinity).padding(.bottom, 10)
        Divider()
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
        if review.writing != nil {
          Divider()
          CommentBox()
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .environment(review)
    .environment(\.textHost, textHost)
    .environment(\.openURL, OpenURLAction { url in
      guard ["http", "https", "mailto"].contains(url.scheme) else { return .discarded }
      model.open(link: url)
      return .handled
    })
    .sheet(item: $review.editor) { editor in
      EditorSheet(editor: editor, review: review).environment(review).environment(\.textHost, textHost)
    }
    .confirmationDialog(review.pending?.title ?? "", isPresented: Binding(get: { review.pending != nil }, set: { if !$0 { review.pending = nil } }),
                        titleVisibility: .visible, presenting: review.pending) { item in
      Button(item.title, role: item.isLoss ? .destructive : nil) { review.perform(item.change) }
    } message: { item in
      Text("\(review.ref.repository) \(review.ref.label) · \(data.text("headBranch")) → \(data.text("baseBranch"))"
        + (item.note.map { "\n" + $0 } ?? ""))
    }
    .onChange(of: review.picking != nil) { _, picking in if picking { review.tab = .summary } }
    .confirmationDialog("Discard line comments and load new commits?", isPresented: $discard) {
      Button("Discard and Reload", role: .destructive) { review.drafts = []; review.composing = nil; review.saveDrafts(); reload() }
    }
    .task(id: server?.connection.map(ObjectIdentifier.init)) {
      review.server = server
      review.revision += 1
      await watch(server?.connection) { review.revision += 1 }
    }
    .task(id: review.revision) { await review.load() }
    .task(id: server?.connection.map(ObjectIdentifier.init)) {
      while server?.connection != nil && !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
        review.revision += 1
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .requestTab)) { event in
      if let value = event.object as? String, let tab = Tab(rawValue: value), tabs.contains(tab) { review.tab = tab }
    }
    .onReceive(NotificationCenter.default.publisher(for: .requestErrand)) { event in
      if let errand = (event.object as? String).flatMap(Errand.init) { review.hand(errand, model: model) }
      else if event.object as? String == "checks" { showsChecks = true }
      else if event.object as? String == "labels" { review.picking = .labels }
      else if event.object as? String == "reviewers" { review.picking = .reviewers }
      else if event.object as? String == "review" { review.write(.review) }
      else if event.object as? String == "comment" { review.write(.comment) }
      // Nor can a menu be opened there to quote from.
      else if let value = event.object as? String, value.hasPrefix("comment:") { review.quote(String(value.dropFirst(8))) }
    }
  }

  @ViewBuilder private var checkout: some View {
    Menu(review.preparing ? "Checking Out…" : "Check Out", systemImage: "arrow.triangle.branch") {
      CheckOutItems()
    }.fixedSize().disabled(review.preparing)
    if permissions.can("approve-workflows") {
      Button(armedWorkflows ? "Confirm Approve?" : "Approve Workflows to Run", systemImage: "play") {
        if armedWorkflows { review.perform(.action("approve-workflows")) }
        armedWorkflows.toggle()
      }.disabled(review.saving).help("Their code runs with this repository’s permissions.")
    }
  }

  @ViewBuilder private var reviewing: some View {
    if permissions.allows("comment") {
      Button("Comment", systemImage: "bubble.left") { review.write(.comment) }.labelStyle(.iconOnly).help("Comment")
    }
    ApproveButton()
    // Finish Review says the same where Approve would be.
    if !permissions.verdicts.isEmpty && !(review.viewerReview != nil && review.startedReview) {
      Button(review.drafts.isEmpty ? "Review…" : "Review (\(review.drafts.count))…") { review.write(.review) }
        .disabled(review.newer)
    }
    PrimaryButton()
  }

  private var textHost: TextHost {
    TextHost(page: data.webURL?.deletingLastPathComponent().deletingLastPathComponent(), server: review.server,
             folder: data.text("workspaceRoot"), repository: review.ref.repository)
  }

  private func reload() {
    review.newer = false
    review.data = .null
    review.activity = .null
    review.commit = nil
    review.path = nil
    review.revision += 1
  }

  private func notice(_ text: String) -> some View {
    HStack {
      Text(text).textSelection(.enabled)
      Button("Retry") { review.revision += 1 }
    }.font(.callout).padding(10)
  }

  private var picker: some View {
    @Bindable var review = review
    return Picker("View", selection: $review.tab) {
      ForEach(tabs, id: \.self) { Text($0.rawValue) }
    }.labelsHidden()
  }

  @ViewBuilder private var content: some View {
    switch review.tab {
    case .summary: Summary()
    case .guide: Guide()
    case .files: Files()
    case .artifacts:
      if let host = Artifact.page(data) { Artifacts(host: host) } else { Summary() }
    case .timeline, .commits:
      if let error = review.activityError { notice(error) }
      else if review.activity.isNull { ProgressView() }
      else if review.tab == .timeline { Timeline() }
      else { Commits() }
    }
  }
}

/// A comment on lines while it is being written.
struct Composing: Equatable {
  var draft: JSON
  var text = ""
  /// The pending comment this one rewrites.
  var replaces: Int?
  /// What an agent is told the lines are.
  var lines = 0...0
  var range = ""
  var diff = ""
}
