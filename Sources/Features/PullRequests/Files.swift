import O2Core
import SwiftUI
import T3Kit

struct Files: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  @Environment(\.textHost) private var textHost
  @Environment(\.openURL) private var openURL
  @AppStorage("pullRequests.splitDiff") private var split = false
  @State private var files = [Patch]()
  @State private var viewed = [String: String]()
  @State private var problem: String?
  @State private var retry = 0
  @State private var loading = false
  @State private var truncated = false
  @State private var selection: ClosedRange<Int>?
  /// The colours of the file on screen, which follow it.
  @State private var painted: (file: UUID, colors: [[Syntax.Token]])?
  @State private var elsewhere = false
  @State private var pathRequest: String?

  private var file: Patch? { files.first(where: { $0.path == review.path }) ?? files.first }
  private var canMark: Bool { review.commit == nil && review.permissions.host["viewedFiles"] != nil }
  private var taskKey: String { "\(retry) \(review.data.text("headSha")) \(review.commit ?? "") \(pathRequest ?? "")" }
  private var stops: [Stop] { Stop.all(review.threads, in: files, placing: review.commit == nil) }
  private var beside: Bool { if case .thread = model.destination { true } else { false } }
  private var canComment: Bool { review.commit == nil && !review.newer && (review.permissions.canCommentOnLines || beside) }

  var body: some View {
    VStack(spacing: 0) {
      if let commit = review.commit {
        HStack {
          Text(String(commit.prefix(10))).monospaced()
          Spacer()
          Button("All Changes") { review.showFile(nil) }
        }.padding(8)
      }
      if let problem {
        HStack { Text(problem).textSelection(.enabled); Button("Retry") { retry += 1 } }.padding(8)
      }
      if truncated { Text("The host returned only part of this diff.").foregroundStyle(.secondary).padding(6) }
      if loading { ProgressView().controlSize(.small).frame(maxHeight: .infinity) }
      else if let file {
        controls(file)
        Divider()
        unplaced
        if file.omitted {
          ContentUnavailableView {
            Label("Diff Omitted", systemImage: "doc")
          } actions: {
            if pathRequest == nil { Button("Load File") { pathRequest = file.path } }
          }
        } else if file.lines.isEmpty {
          ContentUnavailableView("No Text Changes", systemImage: "doc", description: Text(file.old ?? file.path))
        } else {
          diff(file)
        }
      } else if problem == nil {
        ContentUnavailableView("No File Changes", systemImage: "doc")
      }
    }
    .task(id: taskKey) { await load() }
    .task(id: file?.id) {
      guard let file else { return }
      let colors = await Patch.paint(file)
      if !Task.isCancelled { painted = (file.id, colors) }
    }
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
      // A studio run can't press the toggle.
      if event.object as? String == "split" { split.toggle() }
    }
    .onReceive(NotificationCenter.default.publisher(for: .commentOnLines)) { event in
      // A studio run picks the lines, which a person selects by dragging.
      if let file, let lines = event.object as? ClosedRange<Int> { selection = lines; review.compose(file, lines) }
    }
    // The other layout starts with nothing selected.
    .onChange(of: split) { selection = nil }
    .onChange(of: stops.count, initial: true) { PullRequestsFeature.conversations = stops.count }
    .onDisappear { PullRequestsFeature.conversations = 0 }
  }

  private func diff(_ file: Patch) -> some View {
    let jump = review.jump.flatMap { jump in
      stops.first { $0.thread == jump.thread && $0.path == file.path }?.row.map { Jump(row: $0, number: jump.number) }
    }
    let drafted = review.commit == nil ? review.drafts + [review.composing?.draft].compactMap { $0 } : []
    var marked = file.marked(threads: review.threads, drafts: drafted)
    for draft in drafted { if let rows = file.rows(ofDraft: draft) { marked.formUnion(rows) } }
    let host = textHost, open = openURL, review = review, model = model
    return PatchText(
      file: file, marked: marked, colors: painted?.file == file.id ? painted?.colors ?? [] : [], slots: review.slots(file),
      split: split, jump: jump, selection: $selection,
      card: { row in
        AnyView(LineNotes(file: file, row: row).environment(review).environment(model)
          .environment(\.textHost, host).environment(\.openURL, open))
      },
      comment: canComment ? { if let selection { review.compose(file, selection) } } : nil)
  }

  /// Conversations whose line this diff does not show, out of the way until asked for.
  @ViewBuilder private var unplaced: some View {
    let ids = stops.filter { $0.row == nil }.map(\.thread)
    if !ids.isEmpty {
      let threads = ids.compactMap { id in review.threads.first { $0.text("id") == id } }
      // A jump to one of them opens the list.
      let sought = review.jump.map { ids.contains($0.thread) } ?? false
      VStack(alignment: .leading, spacing: 0) {
        Button { elsewhere.toggle() } label: {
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
    guard let next = Stop.step(open.isEmpty ? all : open, from: review.focus, file: file?.path, in: files, by: direction),
      let thread = review.threads.first(where: { $0.text("id") == next.thread }) else { return }
    selection = nil
    pathRequest = nil
    let shown = review.path
    review.showThread(thread)
    // A thread of a file that is not listed keeps the file on screen.
    if !files.contains(where: { $0.path == next.path }) { review.path = shown }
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
      }.labelStyle(.iconOnly)
    }
  }

  private func controls(_ file: Patch) -> some View {
    let index = files.firstIndex(where: { $0.id == file.id }) ?? 0
    let open = Dictionary(grouping: review.threads.filter { !$0.has("isResolved") }) { $0.text("path") }
    return VStack(spacing: 7) {
      HStack {
        Button("Previous File", systemImage: "chevron.left") { select(index - 1) }.disabled(index == 0)
        Picker("File", selection: Binding(get: { file.id }, set: { id in
          if let i = files.firstIndex(where: { $0.id == id }) { select(i) }
        })) {
          ForEach(files) { item in
            Text((viewed[item.path] == "viewed" ? "✓ " : "") + item.path + (open[item.path].map { "  (\($0.count))" } ?? "")).tag(item.id)
          }
        }.labelsHidden().truncationMode(.middle).help(file.path)
        Button("Next File", systemImage: "chevron.right") { select(index + 1) }.disabled(index + 1 >= files.count)
      }.labelStyle(.iconOnly)
      HStack(spacing: 10) {
        Text("\(index + 1)/\(files.count)").foregroundStyle(.secondary).fixedSize()
        Counts(added: file.added, removed: file.removed).fixedSize()
        Spacer(minLength: 0)
        conversationStepper
        if canMark {
          Toggle(viewed[file.path] == "dismissed" ? "Changed" : "Viewed", isOn: Binding(
            get: { viewed[file.path] == "viewed" },
            set: { review.perform(.viewed(file.path, $0)) }
          )).disabled(review.saving || review.newer).fixedSize()
        }
        Toggle("Side by Side", systemImage: "rectangle.split.2x1", isOn: $split)
          .toggleStyle(.button).labelStyle(.iconOnly).help("Side by Side")
        if canComment {
          Button("Comment on Line", systemImage: "text.bubble") {
            if let selection { review.compose(file, selection) }
          }.labelStyle(.iconOnly).disabled(selection.flatMap { file.draft($0, range: false) } == nil)
            .help("Select lines to add a comment")
        }
      }
    }.controlSize(.small).padding(10)
  }

  private func select(_ index: Int) {
    guard files.indices.contains(index) else { return }
    selection = nil
    review.jump = nil
    review.focus = nil
    review.path = files[index].path
    pathRequest = nil
  }

  private func load() async {
    guard let session = review.server?.session else { problem = "This machine is offline."; return }
    loading = true
    problem = nil
    selection = nil
    defer { if !Task.isCancelled { loading = false } }
    do {
      let input = review.ref.input.adding(["commit": JSON(review.commit), "path": JSON(pathRequest)])
      let fakes = PullRequestsFeature.fakes
      let result = fakes.has("offline") ? (Patch.parse(fakes.text("diff")), false) : try await Patch.load(session: session, input: input)
      try Task.checkCancellation()
      if let pathRequest {
        if let index = files.firstIndex(where: { $0.path == pathRequest }), let patch = result.0.first(where: { $0.path == pathRequest && !$0.omitted }) {
          files[index] = patch
        } else { problem = "This file’s diff isn’t available." }
      } else {
        (files, truncated) = result
        if !files.contains(where: { $0.path == review.path }) { review.path = files.first?.path }
      }
    } catch { if !Task.isCancelled { problem = explain(error) } }
  }
}
