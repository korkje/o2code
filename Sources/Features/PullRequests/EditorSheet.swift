import O2Core
import SwiftUI
import T3Kit

/// Rewriting the title and description, or a comment.
struct EditorSheet: View {
  @Environment(\.dismiss) private var dismiss
  let editor: Editor
  let review: Review
  @State private var title = ""
  @State private var message = ""
  @State private var problem: String?
  @State private var busy = false
  @State private var original: JSON = .null
  @State private var typing = false

  private var trimmed: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var valid: Bool {
    guard !busy, message.utf16.count <= 65536 else { return false }
    return switch editor {
    case .edit: !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.utf16.count <= 1024
    case .rewrite: !trimmed.isEmpty
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(editor.id).font(.headline)
      Text("\(review.ref.repository) \(review.ref.label)").foregroundStyle(.secondary)
      if case .edit = editor { TextField("Title", text: $title) }
      MarkdownField(label: "Markdown text", text: $message, height: 180, typing: $typing, editable: !busy, fixed: true,
                    submit: submit, cancel: { if !busy { dismiss() } })
        .frame(minHeight: 155, idealHeight: 210, maxHeight: 320)
      if message.utf16.count > 65536 { Text("Shorten the text to 65,536 characters.") }
      if let problem { Text(problem).textSelection(.enabled) }
      HStack {
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        // In the text, Return is a new line and Esc closes its list first.
        Button("Cancel") { dismiss() }.keyboardShortcut(typing ? nil : .cancelAction).disabled(busy)
        Button("Save Changes", action: submit)
          .buttonStyle(.borderedProminent).keyboardShortcut(typing ? nil : .defaultAction).disabled(!valid)
      }
    }.padding(20).frame(width: 460).interactiveDismissDisabled(busy)
      .onAppear {
        original = review.data
        switch editor {
        case .edit: title = original.text("title"); message = original.text("body")
        case .rewrite(let comment): message = comment.text("body")
        }
      }
  }

  private func submit() {
    guard valid else { return }
    switch editor {
    case .rewrite(let comment): send(.editComment(comment.text("id"), comment.text("kind"), message))
    case .edit:
      guard original["title"] == review.data["title"], original["body"] == review.data["body"] else {
        problem = "The title or description changed while you were editing. Copy your edits before reopening."
        return
      }
      send(.edit(title.trimmingCharacters(in: .whitespacesAndNewlines), message))
    }
  }

  private func send(_ change: Change) {
    busy = true
    Task {
      defer { busy = false }
      do {
        try await review.send(change)
        dismiss()
      } catch { problem = explain(error) }
    }
  }
}

/// The labels or reviewers to turn on and off, each at once.
struct CandidatePicker: View {
  @Environment(Review.self) private var review
  let labels: Bool
  @State private var search = ""
  @State private var candidates = [JSON]()
  @State private var loading = false
  @State private var truncated = false
  @State private var busy = false
  @State private var problem: String?
  @State private var retry = 0

  var body: some View {
    VStack(alignment: .leading) {
      SearchField("Search", text: $search)
      let rows = candidates.filter { search.isEmpty || $0.text(labels ? "name" : "login").localizedStandardContains(search) || $0.text("name").localizedStandardContains(search) }
      List(rows, id: \.self) { item in
        let selected = item.has(labels ? "isApplied" : "isRequested")
        Button {
          send(labels ? .label(item) : .reviewer(item))
        } label: {
          HStack {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            Text(item.text(labels ? "name" : "login"))
            Text(item.text(labels ? "description" : "kind")).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
          }.contentShape(.rect)
        }.buttonStyle(.plain).disabled(busy).accessibilityValue(selected ? "Selected" : "Unselected")
      }.frame(height: 250)
      if loading { ProgressView().controlSize(.small) }
      else if rows.isEmpty { Text("No matches.") }
      if truncated { Text("Only some results are available.").foregroundStyle(.secondary) }
      if let problem {
        Text(problem).textSelection(.enabled)
        Button("Retry") { retry += 1 }
      }
    }
    .padding(12).frame(width: 320)
    .task(id: "\(retry) \(search)") {
      guard let connection = review.connection else { problem = "This machine is offline."; return }
      loading = true
      defer { if !Task.isCancelled { loading = false } }
      do {
        try await Task.sleep(for: .milliseconds(200))
        var input = review.ref.input
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !labels, !query.isEmpty, query.utf16.count <= 100, review.permissions.host["reviewers"]?.has("searchCandidates") == true {
          input = input.adding(["query": JSON(query)])
        }
        let result = try await PullRequestsFeature.read(labels ? "labelCandidates" : "reviewerCandidates", input, from: connection)
        try Task.checkCancellation()
        candidates = result.items("candidates")
        truncated = result.has("truncated")
        problem = nil
      } catch { if !Task.isCancelled { problem = explain(error) } }
    }
  }

  private func send(_ change: Change) {
    busy = true
    Task {
      defer { busy = false }
      do {
        try await review.send(change)
        retry += 1
      } catch { problem = explain(error) }
    }
  }
}
