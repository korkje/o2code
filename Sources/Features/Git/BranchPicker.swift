import O2Core
import SwiftUI
import T3Kit

/// The details card's branch row. It replaces the plain name the app shows without this part.
struct BranchRow: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  var body: some View {
    @Bindable var center = GitCenter.shared
    let place = model.gitPlace
    let repo = place.flatMap { center.watch.repo(at: $0) }
    if model.hasRepository(thread) {
      VStack(alignment: .leading, spacing: 0) {
        Button { center.showsBranches = true } label: {
          HStack(spacing: 6) {
            Label(name(repo), systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if let repo, repo.ahead + repo.behind > 0 { Drift(ahead: repo.ahead, behind: repo.behind) }
            Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(.secondary).frame(width: 14)
          }
          .contentShape(.rect)
        }
        .disabled(place == nil)
        .help("Switch or create a branch")
        .popover(isPresented: $center.showsBranches, arrowEdge: .leading) {
          if let place { BranchPicker(place: place).frame(width: 360, height: 420) }
        }
        if let caption = caption(repo) {
          Text(caption).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            .padding(.leading, 34).padding(.trailing, 8).padding(.bottom, 2).help(caption)
        }
      }
      .onAppear { center.branchRowsShown += 1 }
      .onDisappear { center.branchRowsShown -= 1 }
    }
  }

  private func name(_ repo: Repo?) -> String {
    if let repo { return repo.branch ?? "Detached HEAD" }
    return thread.branch ?? "No branch"
  }

  private func caption(_ repo: Repo?) -> String? {
    let mismatch = BranchMismatch.find(isWorktreeMode: false, worktree: thread.worktree, thread: thread.branch, current: repo?.branch)
    return mismatch.map { "This thread was on \($0.thread)" }
  }
}

/// Another branch is checked out than the one this thread worked on, so its next message would land there.
struct BranchBanner: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadModel
  /// Closed for as long as the two branches stay what they are.
  private static let closed = Closed()
  @Observable fileprivate final class Closed { var keys: Set<String> = [] }

  var body: some View {
    if let summary = model.thread(thread.id), summary.id == model.selectedThread?.id, let place = model.gitPlace, model.hasRepository(summary),
      let mismatch = BranchMismatch.find(isWorktreeMode: false, worktree: summary.worktree, thread: summary.branch, current: GitCenter.shared.watch.repo(at: place)?.branch)
    {
      let key = "\(summary.id) \(mismatch.thread) \(mismatch.current)"
      if !Self.closed.keys.contains(key) {
        HStack(spacing: 10) {
          Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).accessibilityHidden(true)
          Text("This thread was on \(Text(mismatch.thread).fontWeight(.medium)). \(mismatch.current) is checked out now.")
            .lineLimit(2).truncationMode(.middle)
          Spacer(minLength: 8)
          Button("Switch Back") { GitCenter.shared.restore(mismatch.thread, thread: summary, place: place, model: model) }
            .disabled(GitCenter.shared.activity(place.checkout).isBusy || thread.detail.activeRun != nil).help("Check out \(mismatch.thread)")
          Button("Dismiss", systemImage: "xmark") { Self.closed.keys.insert(key) }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
      }
    }
  }
}

/// Commits to push and to pull.
struct Drift: View {
  let ahead: Int
  let behind: Int

  var body: some View {
    HStack(spacing: 4) {
      if ahead > 0 { Text("↑\(ahead)") }
      if behind > 0 { Text("↓\(behind)") }
    }
    .font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(ahead) to push, \(behind) to pull")
  }
}

/// Search, pick or create a branch, and see which threads work in which worktree.
struct BranchPicker: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let place: Place

  private struct Removal {
    var path: String
    var threads: [String]
    var failure: String?
  }

  @State private var list = BranchList()
  @State private var query = ""
  @State private var kind = BranchList.Kind.all
  @State private var marked: String?
  @State private var removal: Removal?
  @State private var reload = 0
  @FocusState private var isSearching: Bool

  private var thread: ThreadSummary? { model.selectedThread }
  private var project: Project? { thread.flatMap { model.project($0.projectRef) } }

  private struct Search: Hashable {
    var followed: Followed
    var query: String
    var kind: BranchList.Kind
  }

  /// What the search would make, when no branch already has that name.
  private var newName: String? {
    let name = Branch.newName(query)
    return name.isEmpty || list.branches.contains { $0.name == name } ? nil : name
  }

  /// The pull request typed as a number or pasted as an address (parsePullRequestReference).
  private var pullRequest: (label: String, url: URL)? {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if let url = URL(string: text), url.scheme == "https", url.path.contains(/\/(pull|merge_requests|pullrequest|pull-requests)\/\d+/) {
      return ("Open Pull Request", url)
    }
    guard let number = text.wholeMatch(of: /#([1-9]\d*)/)?.1, let repository = project?.repository, repository.contains("/") else { return nil }
    let page = repository.hasPrefix("gitlab") ? "-/merge_requests" : "pull"
    return URL(string: "https://\(repository)/\(page)/\(number)").map { ("Open Pull Request #\(number)", $0) }
  }

  var body: some View {
    let connection = model.server(place.checkout.server)?.connection
    VStack(spacing: 0) {
      VStack(spacing: 8) {
        SearchField("Search or Name a New Branch", text: $query, focus: $isSearching)
          .onSubmit(pickMarked)
          .onKeyPress(.downArrow) { step(1) }
          .onKeyPress(.upArrow) { step(-1) }
        Picker("Show", selection: $kind) {
          ForEach(BranchList.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
      }
      .padding(12)
      Divider()
      content
      Divider()
      Text("Showing \(list.branches.count) of \(max(list.total, list.branches.count)) branches")
        .font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
    }
    .onAppear { isSearching = true }
    .task(id: Search(followed: Followed(place.checkout, connection, more: reload), query: query, kind: kind)) {
      guard let connection else { return }
      if !query.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
      if Task.isCancelled { return }
      marked = nil
      await list.load(connection, folder: place.folder, query: query, kind: kind)
    }
    .alert(
      removal?.failure == nil ? "Remove worktree?" : "Remove it anyway?",
      isPresented: .init(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal
    ) { asked in
      Button(asked.failure == nil ? "Remove Worktree" : "Remove Anyway", role: .destructive) { remove(asked) }
      Button("Cancel", role: .cancel) {}
    } message: { asked in
      Text(removalMessage(asked))
    }
  }

  @ViewBuilder private var content: some View {
    if let problem = list.problem {
      ContentUnavailableView {
        Label("Couldn’t List Branches", systemImage: "exclamationmark.triangle")
      } description: {
        Text(problem)
      } actions: {
        Button("Try Again") { reload += 1 }
      }
    } else if model.server(place.checkout.server)?.connection == nil {
      ContentUnavailableView("Not Connected", systemImage: "bolt.horizontal.circle", description: Text("Branches show once the server is back."))
    } else if !list.isLoaded {
      ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 1) {
            // Its panel has Check Out, into a new worktree or this folder.
            if let pullRequest {
              Button {
                model.open(link: pullRequest.url)
                dismiss()
              } label: {
                Label(pullRequest.label, systemImage: "arrow.triangle.pull")
                  .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 5).contentShape(.rect)
              }
              .buttonStyle(.plain)
            }
            ForEach(list.branches) { row($0).id($0.id) }
            if let newName {
              Button { create() } label: {
                Label("Create New Branch “\(newName)”", systemImage: "plus")
                  .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 5).contentShape(.rect)
              }
              .buttonStyle(.plain)
              .background(marked == Self.createId ? Color.accentColor.opacity(0.2) : .clear, in: .rect(cornerRadius: 6))
              .id(Self.createId)
            }
            if list.nextCursor != nil {
              ProgressView().controlSize(.small).padding(6)
                .onAppear { if let connection = model.server(place.checkout.server)?.connection { Task { await list.loadMore(connection) } } }
            } else if list.branches.isEmpty && newName == nil {
              Text("No branches found.").foregroundStyle(.secondary).padding(20)
            }
          }
          .padding(6)
        }
        .onChange(of: marked) { if let marked { proxy.scrollTo(marked) } }
      }
    }
  }

  private static let createId = " create"

  private var choices: [String] { list.branches.map(\.id) + (newName == nil ? [] : [Self.createId]) }

  private func step(_ offset: Int) -> KeyPress.Result {
    guard !choices.isEmpty else { return .ignored }
    let index = marked.flatMap { choices.firstIndex(of: $0) }
    marked = choices[min(max(index.map { $0 + offset } ?? (offset > 0 ? 0 : choices.count - 1), 0), choices.count - 1)]
    return .handled
  }

  private func pickMarked() {
    let choice = marked ?? (query.isEmpty ? nil : choices.first)
    if choice == Self.createId { create() } else if let branch = list.branches.first(where: { $0.id == choice }) { pick(branch) }
  }

  private func row(_ branch: Branch) -> some View {
    let worktree = branch.worktree.flatMap { isSeparate($0) ? $0 : nil }
    let users = worktree.map(threads(in:)) ?? []
    let isHere = branch.worktree != nil && branch.isCurrent
    var notes: [String] = []
    if branch.isCurrent { notes.append("current") }
    if branch.isDefault { notes.append("default") }
    if branch.isRemote { notes.append("remote") }
    if let worktree { notes.append("worktree \(URL(filePath: worktree).lastPathComponent)") }
    if !users.isEmpty { notes.append("used by " + users.map(\.title).formatted(.list(type: .and))) }
    return HStack(spacing: 6) {
      Button { pick(branch) } label: {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Image(systemName: "checkmark").imageScale(.small).opacity(isHere ? 1 : 0).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 1) {
            Text(branch.name).lineLimit(1).truncationMode(.middle)
            if !notes.isEmpty { Text(notes.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
          }
          Spacer(minLength: 0)
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(isHere ? .isSelected : [])
      if let worktree {
        Menu { actions(branch, worktree: worktree) } label: { Image(systemName: "ellipsis") }
          .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
          .accessibilityLabel("Worktree actions for \(branch.name)")
      }
    }
    .padding(.horizontal, 8).padding(.vertical, 4)
    .background(marked == branch.id ? Color.accentColor.opacity(0.2) : .clear, in: .rect(cornerRadius: 6))
    .help(branch.worktree ?? branch.name)
    .contextMenu {
      if let worktree { actions(branch, worktree: worktree) } else { Button("Copy Branch Name") { Clipboard.copy(branch.name) } }
    }
  }

  @ViewBuilder private func actions(_ branch: Branch, worktree: String) -> some View {
    let server = model.server(place.checkout.server)
    ForEach(threads(in: worktree).filter { $0.id != thread?.id }) { other in
      Button("Show Thread “\(other.title)”") {
        model.destination = .thread(other.ref)
        dismiss()
      }
    }
    if server?.isThisMac == true {
      ForEach(server?.editors ?? [], id: \.self) { editor in
        if editor == "file-manager" { Button("Reveal Worktree in Finder") { model.open(worktree, in: editor) } }
      }
    }
    Button("Copy Branch Name") { Clipboard.copy(branch.name) }
    Button("Copy Worktree Path") { Clipboard.copy(worktree) }
    Divider()
    Button("Remove Worktree…", role: .destructive) { removal = Removal(path: worktree, threads: threads(in: worktree).map(\.title)) }
      .disabled(worktree == thread?.worktree)
  }

  /// The project's own folder is not a worktree anyone can remove.
  private func isSeparate(_ worktree: String) -> Bool {
    guard let project else { return false }
    return !(project.path == worktree || project.path.hasPrefix(worktree + "/"))
  }

  private func threads(in worktree: String) -> [ThreadSummary] {
    (model.server(place.checkout.server)?.shell.threads.values.filter { $0.worktree == worktree && !$0.isArchived } ?? [])
      .sorted { $0.title < $1.title }
  }

  private func pick(_ branch: Branch) {
    guard let thread, let project else { return }
    GitCenter.shared.select(branch, thread: thread, project: project, model: model)
    dismiss()
  }

  private func create() {
    guard let thread, let project else { return }
    GitCenter.shared.createBranch(query, thread: thread, project: project, model: model)
    dismiss()
  }

  private func removalMessage(_ asked: Removal) -> String {
    var text = asked.failure.map { "Git didn’t remove it: \($0)\nRemoving it anyway deletes its uncommitted changes." }
      ?? "This deletes the folder \(asked.path). The branch is kept."
    if !asked.threads.isEmpty { text += "\n\nThreads working there lose their folder: \(asked.threads.formatted(.list(type: .and)))." }
    return text
  }

  private func remove(_ asked: Removal) {
    guard let project else { return }
    GitCenter.shared.removeWorktree(asked.path, project: project, force: asked.failure != nil, model: model) { failed in
      if let failed {
        if asked.failure == nil { removal = Removal(path: asked.path, threads: asked.threads, failure: failed) } else { model.problem = failed }
      } else {
        reload += 1
      }
    }
  }
}
