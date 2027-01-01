import O2Core
import SwiftUI
import T3Kit

/// The Code tab: every changed file down one page, each folded until asked for.
struct Files: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  @AppStorage("diffSplit") private var split = false
  @AppStorage("diffWrap") private var wrapSetting = true
  @AppStorage("diffIgnoreWhitespace") private var whitespaceSetting = true
  @AppStorage("diffFilesCollapsed") private var startsFolded = true
  @AppStorage("pullRequests.hideTestFiles") private var hideTests = false
  /// This view only, as in T3: the setting stays as it is.
  @State private var whitespaceHere: Bool?
  @State private var wrapHere: Bool?
  /// As the host sent them, and as they are shown.
  @State private var files = [Patch]()
  @State private var shown = [Patch]()
  @State private var viewed = [String: String]()
  @State private var problem: String?
  @State private var retry = 0
  @State private var loading = false
  @State private var truncated = false
  @State private var selection: LineSelection?
  @State private var elsewhere = false
  @State private var jumping = false
  @State private var search = ""

  struct LineSelection: Equatable {
    var path: String
    var rows: ClosedRange<Int>
  }

  private var hidesWhitespace: Bool { whitespaceHere ?? whitespaceSetting }
  private var wraps: Bool { wrapHere ?? wrapSetting }
  private var canMark: Bool { review.commit == nil && review.permissions.host["viewedFiles"] != nil }
  private var taskKey: String { "\(retry) \(review.data.text("headSha")) \(review.commit ?? "")" }
  private var listed: [Patch] { hideTests ? shown.filter { !ChangedFile.isTest($0.path) } : shown }
  private var stops: [Stop] { Stop.all(review.threads, in: listed, placing: review.commit == nil) }
  private var beside: Bool { if case .thread = model.destination { true } else { false } }
  private var canComment: Bool { review.commit == nil && !review.newer && (review.permissions.canCommentOnLines || beside) }

  private func isOpen(_ path: String) -> Bool { review.opened[path] ?? !startsFolded }
  private func open(_ path: String, _ value: Bool) {
    review.opened[path] = value
    if !value && selection?.path == path { selection = nil }
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Divider()
      if let problem {
        HStack { Text(problem).textSelection(.enabled); Button("Retry") { retry += 1 } }.padding(8)
      }
      unplaced
      if loading && files.isEmpty {
        ProgressView().controlSize(.small).frame(maxHeight: .infinity)
      } else if listed.isEmpty {
        if problem == nil {
          ContentUnavailableView {
            Label(shown.isEmpty ? "No File Changes" : "Only Test Files Changed", systemImage: "doc")
          } actions: {
            if !shown.isEmpty { Button("Show Test Files") { hideTests = false } }
          }.frame(maxHeight: .infinity)
        } else { Spacer() }
      } else {
        page
      }
    }
    .task(id: taskKey) { await load() }
    .onChange(of: hidesWhitespace) { selection = nil; arrange() }
    .task(id: review.revision) {
      guard canMark, let connection = review.connection else { return }
      do {
        let result = try await PullRequestsFeature.read("filesViewed", review.ref.input, from: connection)
        try Task.checkCancellation()
        viewed = Dictionary(result.items("files").map { ($0.text("path"), $0.text("state")) }, uniquingKeysWith: { $1 })
      } catch { if !Task.isCancelled { review.refusal = explain(error) } }
    }
    .onReceive(NotificationCenter.default.publisher(for: .stepConversation)) { event in
      if let direction = event.object as? Int { step(direction) }
    }
    .onReceive(NotificationCenter.default.publisher(for: .requestErrand)) { event in
      // A studio run can't press the toolbar.
      switch event.object as? String {
      case "split": split.toggle()
      case "whitespace": whitespaceHere = !hidesWhitespace
      case "wrap": wrapHere = !wraps
      case "tests": hideTests.toggle()
      case "expand": toggleAll()
      case "first": if let file = listed.first { open(file.path, !isOpen(file.path)) }
      case "files": jumping = true
      default: break
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .commentOnLines)) { event in
      // A studio run picks the lines, which a person selects by dragging.
      if let file = listed.first(where: { isOpen($0.path) }), let rows = event.object as? ClosedRange<Int> {
        selection = LineSelection(path: file.path, rows: rows)
        review.compose(file, rows)
      }
    }
    // The other layout starts with nothing selected.
    .onChange(of: split) { selection = nil }
    .onChange(of: stops.count, initial: true) { PullRequestsFeature.conversations = stops.count }
    .onDisappear { PullRequestsFeature.conversations = 0 }
  }

  private var page: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
          if truncated { Text("The host returned only part of this diff.").foregroundStyle(.secondary).padding(8) }
          ForEach(listed, id: \.path) { file in
            Section {
              if isOpen(file.path) {
                FileBody(
                  file: file, split: split, wraps: wraps, canComment: canComment,
                  selection: Binding(
                    get: { selection?.path == file.path ? selection?.rows : nil },
                    set: { rows in
                      if let rows { selection = LineSelection(path: file.path, rows: rows) }
                      else if selection?.path == file.path { selection = nil }
                    }),
                  loadFile: { Task { await load(file: file.path) } })
              }
              Divider()
            } header: {
              header(file).id(file.path)
            }
          }
        }
      }
      // A file asked for from elsewhere: a commit, the guide, a conversation or the list of files.
      .task(id: "\(review.reveal) \(listed.count)") {
        guard let path = review.path, review.reveal != review.revealed, listed.contains(where: { $0.path == path }) else { return }
        review.revealed = review.reveal
        open(path, true)
        proxy.scrollTo(path, anchor: .top)
      }
    }
  }

  private func header(_ file: Patch) -> some View {
    let open = isOpen(file.path)
    let talk = review.threads.filter { $0.text("path") == file.path && !$0.has("isResolved") }.count
    return HStack(spacing: 8) {
      Button { self.open(file.path, !open) } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary)
            .rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
          Text(file.old.map { $0 != file.path ? "\($0) → \(file.path)" : file.path } ?? file.path)
            .font(.callout.monospaced()).lineLimit(1).truncationMode(.head)
          Spacer(minLength: 4)
        }.contentShape(.rect)
      }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed").help(file.path)
      if talk > 0 { Label("\(talk)", systemImage: "bubble.left").labelStyle(CloseLabel()).font(.caption).foregroundStyle(.secondary) }
      Counts(added: file.added, removed: file.removed).fixedSize()
      if canMark {
        Toggle(viewed[file.path] == "dismissed" ? "Changed" : "Viewed", isOn: Binding(
          get: { viewed[file.path] == "viewed" },
          set: { value in
            viewed[file.path] = value ? "viewed" : "unviewed"
            // A file that has been read folds away.
            self.open(file.path, !value)
            review.perform(.viewed(file.path, value))
          }
        )).disabled(review.saving || review.newer).fixedSize().controlSize(.small)
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 6)
    .background(.background)
    .overlay(alignment: .bottom) { if open { Divider() } }
  }

  private var toolbar: some View {
    let commits = review.activity.items("commits")
    let count = listed.count
    let read = listed.filter { viewed[$0.path] == "viewed" }.count
    let hidden = shown.count - count
    let allFolded = !listed.contains { isOpen($0.path) }
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Menu {
          Button("All Commits") { review.showCommit(nil) }
          Divider()
          ForEach(commits.reversed(), id: \.self) { commit in
            Button("\(commit.text("oid").prefix(7))  \(commit.text("messageHeadline"))") { review.showCommit(commit.text("oid")) }
          }
        } label: {
          Text(review.commit.map { id in
            commits.first { $0.text("oid") == id }?.text("messageHeadline") ?? String(id.prefix(7))
          } ?? "All Commits").lineLimit(1)
        }
        .frame(maxWidth: 220, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .disabled(commits.isEmpty).help("Which commits the diff covers")
        Spacer(minLength: 4)
        conversationStepper
        if canComment {
          Button("Comment on Line", systemImage: "text.bubble") {
            if let selection, let file = listed.first(where: { $0.path == selection.path }) { review.compose(file, selection.rows) }
          }
          .disabled(selection.flatMap { picked in listed.first { $0.path == picked.path }?.draft(picked.rows, range: false) } == nil)
          .help("Select lines to add a comment")
        }
        Button("Go to File", systemImage: "list.bullet") { jumping = true }.help("Go to a file")
          .popover(isPresented: $jumping) { fileList }
        Button(allFolded ? "Expand All Files" : "Collapse All Files",
               systemImage: allFolded ? "arrow.up.and.line.horizontal.and.arrow.down" : "arrow.down.and.line.horizontal.and.arrow.up") {
          toggleAll()
        }.help(allFolded ? "Expand All Files" : "Collapse All Files").disabled(listed.isEmpty)
        Menu("Diff Options", systemImage: "slider.horizontal.3") {
          Toggle("Hide Whitespace Changes", isOn: Binding(get: { hidesWhitespace }, set: { whitespaceHere = $0 }))
          Toggle("Wrap Lines", isOn: Binding(get: { wraps }, set: { wrapHere = $0 })).disabled(split)
          Toggle("Hide Test Files", isOn: $hideTests)
          Divider()
          Picker("Layout", selection: $split) {
            Text("Stacked").tag(false)
            Text("Side by Side").tag(true)
          }.pickerStyle(.inline)
        }.menuIndicator(.hidden).fixedSize().help("Diff Options")
      }
      .labelStyle(.iconOnly).buttonStyle(.borderless)
      HStack(spacing: 8) {
        Text(count == 1 ? "1 file" : "\(count) files")
        if canMark && count > 0 { Text("\(read) of \(count) viewed") }
        if hidden > 0 { Text(hidden == 1 ? "1 test file hidden" : "\(hidden) test files hidden") }
        Spacer(minLength: 0)
        Counts(added: listed.reduce(0) { $0 + $1.added }, removed: listed.reduce(0) { $0 + $1.removed }).fixedSize()
        if loading { ProgressView().controlSize(.small) }
      }.font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
    }.padding(.horizontal, 12).padding(.vertical, 8)
  }

  /// Where T3 has a tree beside the diff, a list to find a file in.
  private var fileList: some View {
    VStack(spacing: 8) {
      SearchField("Filter Files", text: $search)
      List(listed.filter { search.isEmpty || $0.path.localizedStandardContains(search) }, id: \.path) { file in
        Button {
          jumping = false
          review.showFile(file.path, commit: review.commit)
        } label: {
          HStack(spacing: 6) {
            Image(systemName: viewed[file.path] == "viewed" ? "checkmark.circle.fill" : "doc").foregroundStyle(.secondary)
            VStack(alignment: .leading) {
              Text((file.path as NSString).lastPathComponent).lineLimit(1)
              let folder = (file.path as NSString).deletingLastPathComponent
              if !folder.isEmpty { Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
            }
            Spacer()
            Counts(added: file.added, removed: file.removed).fixedSize()
          }.contentShape(.rect)
        }.buttonStyle(.plain)
      }.frame(height: 320)
    }.padding(10).frame(width: 340)
  }

  private func toggleAll() {
    let expand = !listed.contains { isOpen($0.path) }
    for file in listed { review.opened[file.path] = expand }
    selection = nil
  }

  /// Conversations whose line this diff does not show, out of the way until asked for.
  @ViewBuilder private var unplaced: some View {
    let ids = stops.filter { $0.row == nil }.map(\.thread)
    if !ids.isEmpty {
      let threads = ids.compactMap { id in review.threads.first { $0.text("id") == id } }
      // A jump to one of them opens the list.
      let sought = review.jump.map { ids.contains($0.thread) } ?? false
      VStack(alignment: .leading, spacing: 0) {
        Button { withAnimation(Motion.fold) { elsewhere.toggle() } } label: {
          HStack(spacing: 6) {
            Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary).rotationEffect(.degrees(elsewhere ? 90 : 0))
            Text(ids.count == 1 ? "1 conversation not on this diff" : "\(ids.count) conversations not on this diff").foregroundStyle(.secondary)
            Spacer()
          }.font(.callout).padding(.horizontal, 12).padding(.vertical, 7).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityValue(elsewhere ? "Expanded" : "Collapsed")
        if elsewhere {
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(threads, id: \.identity) { thread in
                  VStack(alignment: .leading, spacing: 4) {
                    Text(thread.text("path") + (thread["line"]?.int.map { ":\($0)" } ?? ""))
                      .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    Conversation(thread: thread, card: true)
                  }.id(thread.text("id"))
                }
              }.padding(.horizontal, 12).padding(.bottom, 8)
            }
            .frame(maxHeight: 280)
            .task(id: review.jump?.number) {
              guard let jump = review.jump, ids.contains(jump.thread) else { return }
              proxy.scrollTo(jump.thread, anchor: .top)
            }
          }
        }
        Divider()
      }
      .onChange(of: sought, initial: true) { if sought { elsewhere = true } }
    }
  }

  private func step(_ direction: Int) {
    let all = stops
    let waiting = Set(review.threads.filter { !$0.has("isResolved") }.map { $0.text("id") })
    // Settled ones are passed over while anything is still open.
    let open = all.filter { waiting.contains($0.thread) }
    guard let next = Stop.step(open.isEmpty ? all : open, from: review.focus, file: review.path, in: listed, by: direction),
      let thread = review.threads.first(where: { $0.text("id") == next.thread }) else { return }
    selection = nil
    let path = review.path
    review.showThread(thread)
    // A thread of a file that is not listed keeps the place.
    if !listed.contains(where: { $0.path == next.path }) { review.path = path }
  }

  @ViewBuilder private var conversationStepper: some View {
    let all = stops
    if !all.isEmpty {
      let waiting = Set(review.threads.filter { !$0.has("isResolved") }.map { $0.text("id") })
      let open = all.filter { waiting.contains($0.thread) }
      let list = open.isEmpty ? all : open
      let index = list.firstIndex { $0.thread == review.focus }
      HStack(spacing: 4) {
        Button("Previous Conversation", systemImage: "chevron.up") { step(-1) }.help("Previous Conversation (⌥⌘↑)")
        Text(index.map { "\($0 + 1)/\(list.count)" } ?? "\(list.count) \(open.isEmpty ? "resolved" : "open")")
          .foregroundStyle(.secondary).monospacedDigit().fixedSize()
          .accessibilityLabel(index.map { "Conversation \($0 + 1) of \(list.count)" } ?? "\(list.count) conversations")
        Button("Next Conversation", systemImage: "chevron.down") { step(1) }.help("Next Conversation (⌥⌘↓)")
      }
    }
  }

  private func arrange() { shown = hidesWhitespace ? files.map { $0.hidingWhitespace() } : files }

  private func read(_ path: String?) async throws -> ([Patch], Bool) {
    guard let session = review.server?.session else { throw ConnectionError.closed("This machine is offline.") }
    let input = review.ref.input.adding(["commit": JSON(review.commit), "path": JSON(path)])
    let fakes = PullRequestsFeature.fakes
    return fakes.has("offline") ? (Patch.parse(fakes.text("diff")), false) : try await Patch.load(session: session, input: input)
  }

  private func load() async {
    loading = true
    problem = nil
    selection = nil
    defer { if !Task.isCancelled { loading = false } }
    do {
      let result = try await read(nil)
      try Task.checkCancellation()
      (files, truncated) = result
      arrange()
    } catch { if !Task.isCancelled { (files, shown) = ([], []); problem = explain(error) } }
  }

  /// A file too large to come with the rest.
  private func load(file path: String) async {
    do {
      let found = try await read(path).0.first { $0.path == path && !$0.omitted }
      if let found, let index = files.firstIndex(where: { $0.path == path }) { files[index] = found; arrange() }
      else { problem = "This file’s diff isn’t available." }
    } catch { problem = explain(error) }
  }
}

/// One open file's diff, as tall as it needs.
private struct FileBody: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  @Environment(\.textHost) private var textHost
  @Environment(\.openURL) private var openURL
  let file: Patch
  let split: Bool
  let wraps: Bool
  let canComment: Bool
  @Binding var selection: ClosedRange<Int>?
  let loadFile: () -> Void
  @State private var height: CGFloat = 60
  /// The colours of the file, which follow it.
  @State private var painted: (file: UUID, colors: [[Syntax.Token]])?

  var body: some View {
    Group {
      if file.omitted {
        HStack {
          Text("Diff omitted.").foregroundStyle(.secondary)
          Button("Load File", action: loadFile)
        }.padding(12)
      } else if file.whitespaceOnly {
        Text("Only whitespace changed.").foregroundStyle(.secondary).padding(12)
      } else if file.lines.isEmpty {
        Text("No text changes.").foregroundStyle(.secondary).padding(12)
      } else {
        diff.frame(height: height)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task(id: file.id) {
      let colors = await Patch.paint(file)
      if !Task.isCancelled { painted = (file.id, colors) }
    }
  }

  private var diff: some View {
    let jump = review.jump.flatMap { jump in
      review.threads.first { $0.text("id") == jump.thread }.flatMap { file.row(of: $0) }.map { Jump(row: $0, number: jump.number) }
    }
    let drafted = review.commit == nil ? review.drafts + [review.composing?.draft].compactMap { $0 } : []
    var marked = file.marked(threads: review.threads, drafts: drafted)
    for draft in drafted { if let rows = file.rows(ofDraft: draft) { marked.formUnion(rows) } }
    let host = textHost, open = openURL, review = review, model = model
    return PatchText(
      file: file, marked: marked, colors: painted?.file == file.id ? painted?.colors ?? [] : [], slots: review.slots(file),
      split: split, wraps: wraps, fits: { height = $0 }, jump: jump, selection: $selection,
      card: { row in
        AnyView(LineNotes(file: file, row: row).environment(review).environment(model)
          .environment(\.textHost, host).environment(\.openURL, open))
      },
      comment: canComment ? { if let selection { review.compose(file, selection) } } : nil)
  }
}
