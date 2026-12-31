import O2Core
import SwiftUI
import T3Kit

struct Files: View {
  @Environment(Review.self) private var review
  @State private var files = [Patch]()
  @State private var viewed = [String: String]()
  @State private var problem: String?
  @State private var retry = 0
  @State private var loading = false
  @State private var truncated = false
  @State private var selection: ClosedRange<Int>?
  @State private var comments = false
  @State private var pathRequest: String?

  private var file: Patch? { files.first(where: { $0.path == review.path }) ?? files.first }
  private var canMark: Bool { review.commit == nil && review.permissions.host["viewedFiles"] != nil }
  private var taskKey: String { "\(retry) \(review.data.text("headSha")) \(review.commit ?? "") \(pathRequest ?? "")" }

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
        if file.omitted {
          ContentUnavailableView {
            Label("Diff Omitted", systemImage: "doc")
          } actions: {
            if pathRequest == nil { Button("Load File") { pathRequest = file.path } }
          }
        } else if file.lines.isEmpty {
          ContentUnavailableView("No Text Changes", systemImage: "doc", description: Text(file.old ?? file.path))
        } else {
          PatchText(file: file, marked: file.marked(threads: review.activity.items("reviewThreads"), drafts: review.commit == nil ? review.drafts : []),
                    selection: $selection)
        }
        let threads = review.activity.items("reviewThreads").filter { $0.text("path") == file.path }
        if !threads.isEmpty {
          Divider()
          DisclosureGroup("\(threads.count) conversations", isExpanded: $comments) {
            ScrollView {
              LazyVStack(alignment: .leading) { ForEach(threads, id: \.self) { Conversation(thread: $0) } }
            }.frame(maxHeight: 190)
          }.padding(8)
        }
      } else if problem == nil {
        ContentUnavailableView("No File Changes", systemImage: "doc")
      }
    }
    .task(id: taskKey) { await load() }
    .task(id: review.revision) {
      guard canMark, let connection = review.connection else { return }
      do {
        let result = try await connection.call("pullRequests.filesViewed", review.ref.input)
        try Task.checkCancellation()
        viewed = Dictionary(result.items("files").map { ($0.text("path"), $0.text("state")) }, uniquingKeysWith: { $1 })
      } catch { if !Task.isCancelled { review.refusal = explain(error) } }
    }
  }

  private func controls(_ file: Patch) -> some View {
    let index = files.firstIndex(where: { $0.id == file.id }) ?? 0
    let draft = selection.flatMap { file.draft($0, range: review.permissions.host["review"]?.has("rangeComment") == true) }
    return VStack(spacing: 7) {
      HStack {
        Button("Previous File", systemImage: "chevron.left") { select(index - 1) }.disabled(index == 0)
        Picker("File", selection: Binding(get: { file.id }, set: { id in
          if let i = files.firstIndex(where: { $0.id == id }) { select(i) }
        })) {
          ForEach(files) { item in Text((viewed[item.path] == "viewed" ? "✓ " : "") + item.path).tag(item.id) }
        }.labelsHidden().truncationMode(.middle).help(file.path)
        Button("Next File", systemImage: "chevron.right") { select(index + 1) }.disabled(index + 1 >= files.count)
      }.labelStyle(.iconOnly)
      HStack {
        Text("\(index + 1)/\(files.count)").foregroundStyle(.secondary)
        Counts(added: file.added, removed: file.removed)
        Spacer()
        if canMark {
          Toggle(viewed[file.path] == "dismissed" ? "Changed" : "Viewed", isOn: Binding(
            get: { viewed[file.path] == "viewed" },
            set: { review.perform(.viewed(file.path, $0)) }
          )).disabled(review.saving || review.newer)
        }
        if review.commit == nil && review.permissions.host["review"]?.has("inlineComment") == true && !review.permissions.verdicts.isEmpty {
          Button("Comment on Line", systemImage: "text.bubble") {
            if let draft { review.editor = .line(draft) }
          }.labelStyle(.iconOnly).disabled(draft == nil || review.newer).help("Select lines to add a review comment")
        }
      }
    }.controlSize(.small).padding(10)
  }

  private func select(_ index: Int) {
    guard files.indices.contains(index) else { return }
    selection = nil
    comments = false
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
      let result = try await Patch.load(session: session, input: input)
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
