import O2Core
import SwiftUI
import T3Kit

struct EditorSheet: View {
  @Environment(\.dismiss) private var dismiss
  let editor: Editor
  let review: Review
  @State private var title = ""
  @State private var message = ""
  @State private var verdict = "comment"
  @State private var problem: String?
  @State private var busy = false
  @State private var search = ""
  @State private var candidates = [JSON]()
  @State private var loading = false
  @State private var truncated = false
  @State private var confirm = false
  /// Closing or reopening, asked for together with the comment.
  @State private var then: String?
  @State private var retry = 0
  @State private var head: JSON?
  @State private var original: JSON = .null
  @State private var typing = false

  private var isLabel: Bool { if case .labels = editor { true } else { false } }
  private var choosing: Bool { if case .reviewers = editor { true } else { isLabel } }
  private var trimmed: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var valid: Bool {
    guard !busy, message.utf16.count <= 65536 else { return false }
    switch editor {
    case .review:
      return !review.newer && review.permissions.verdicts.contains(verdict) &&
        (verdict == "approve" || !trimmed.isEmpty || (!review.drafts.isEmpty && verdict != "request-changes"))
    case .edit: return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.utf16.count <= 1024
    default: return !trimmed.isEmpty
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(editor.id).font(.title2.bold())
      Text("\(review.ref.repository) \(review.ref.label)").foregroundStyle(.secondary)
      if choosing { picker }
      else {
        if case .edit = editor { TextField("Title", text: $title) }
        if case .review = editor { reviewForm }
        MarkdownField(label: "Markdown text", text: $message, height: 180, typing: $typing, editable: !busy, fixed: true,
                      submit: primary, cancel: { if !busy { dismiss() } })
          .frame(minHeight: 155, idealHeight: 210, maxHeight: 320)
        if message.utf16.count > 65536 { Text("Shorten the text to 65,536 characters.") }
      }
      if let problem {
        Text(problem).textSelection(.enabled)
        if choosing { Button("Retry") { retry += 1 } }
      }
      HStack {
        if let followUp {
          Button(followUp == "close" ? "Close with Comment" : "Reopen with Comment") {
            then = followUp
            confirm = true
          }.disabled(!valid)
        }
        if busy || loading { ProgressView().controlSize(.small) }
        Spacer()
        // In the text, Return is a new line and Esc closes its list first.
        Button(choosing ? "Done" : "Cancel") { dismiss() }.keyboardShortcut(typing ? nil : .cancelAction).disabled(busy)
        if !choosing {
          Button(then == nil ? actionTitle : editor.id, action: primary)
            .buttonStyle(.borderedProminent).keyboardShortcut(typing ? nil : .defaultAction).disabled(!valid)
        }
      }
    }.padding(20).frame(width: 460).interactiveDismissDisabled(busy)
      .confirmationDialog("\(actionTitle) on \(review.ref.repository) \(review.ref.label)?", isPresented: $confirm, titleVisibility: .visible) {
        Button(actionTitle) { submit() }
      }
      .onAppear {
        original = review.data
        head = original["headSha"]
        verdict = review.permissions.verdicts.first ?? "comment"
        switch editor {
        case .edit: title = original.text("title"); message = original.text("body")
        case .rewrite(let comment): message = comment.text("body")
        case .quote(let text): message = text.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n") + "\n\n"
        default: break
        }
      }
  }

  private func primary() {
    guard valid else { return }
    then = nil
    if case .rewrite = editor { submit() } else { confirm = true }
  }

  private var followUp: String? {
    switch editor {
    case .comment, .quote: review.permissions.commentFollowUp
    default: nil
    }
  }

  private var actionTitle: String {
    if let then { return then == "close" ? "Close with Comment" : "Reopen with Comment" }
    return switch editor {
    case .review: verdict == "comment" ? "Submit Review" : verdict.human
    case .edit: "Save Changes"
    case .rewrite: "Save Changes"
    default: editor.id
    }
  }

  private var reviewForm: some View {
    VStack(alignment: .leading) {
      Picker("Verdict", selection: $verdict) {
        ForEach(review.permissions.verdicts, id: \.self) { Text($0.human) }
      }.pickerStyle(.segmented).labelsHidden()
      if verdict == "approve" && review.permissions.viewer.has("approvalAdvisory") {
        Text("Your approval may not count toward required reviews.").foregroundStyle(.secondary)
      }
      if !review.drafts.isEmpty {
        List {
          ForEach(Array(review.drafts.enumerated()), id: \.offset) { index, draft in
            HStack {
              VStack(alignment: .leading) {
                Text(draft.text("path")).font(.caption.monospaced())
                Text(draft.text("body")).lineLimit(3)
              }
              Spacer()
              Button("Remove", systemImage: "minus.circle") {
                if review.drafts.indices.contains(index) { review.drafts.remove(at: index); review.saveDrafts() }
              }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
          }
        }.frame(height: 120)
      }
    }
  }

  private var picker: some View {
    VStack {
      SearchField("Search", text: $search)
      let rows = candidates.filter { search.isEmpty || $0.text(isLabel ? "name" : "login").localizedStandardContains(search) || $0.text("name").localizedStandardContains(search) }
      List(rows, id: \.self) { item in
        let selected = item.has(isLabel ? "isApplied" : "isRequested")
        Button {
          send(isLabel ? .label(item) : .reviewer(item), close: false)
        } label: {
          HStack {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            Text(item.text(isLabel ? "name" : "login"))
            Text(item.text(isLabel ? "description" : "kind")).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
          }.contentShape(.rect)
        }.buttonStyle(.plain).disabled(busy).accessibilityValue(selected ? "Selected" : "Unselected")
      }.frame(height: 250)
      if rows.isEmpty && !loading { Text("No matches.") }
      if truncated { Text("Only some results are available.").foregroundStyle(.secondary) }
    }.task(id: "\(retry) \(search)") {
      guard let connection = review.connection else { problem = "This machine is offline."; return }
      loading = true
      defer { if !Task.isCancelled { loading = false } }
      do {
        try await Task.sleep(for: .milliseconds(200))
        var input = review.ref.input
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isLabel, !query.isEmpty, query.utf16.count <= 100, review.permissions.host["reviewers"]?.has("searchCandidates") == true {
          input = input.adding(["query": JSON(query)])
        }
        let result = try await connection.call(isLabel ? "pullRequests.labelCandidates" : "pullRequests.reviewerCandidates", input)
        try Task.checkCancellation()
        candidates = result.items("candidates")
        truncated = result.has("truncated")
        problem = nil
      } catch { if !Task.isCancelled { problem = explain(error) } }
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
    case .review:
      guard head == review.data["headSha"] else { problem = "Load new commits before submitting."; return }
      send(.review(verdict, message, review.drafts))
    case .quote, .comment:
      if let then { close(with: then) } else { send(.comment(message)) }
    default: break
    }
  }

  private func close(with action: String) {
    busy = true
    Task {
      defer { busy = false }
      do {
        review.refusal = try await Change.comment(message, then: action) { try await review.send($0) }
        dismiss()
      } catch { problem = explain(error) }
    }
  }

  private func send(_ change: Change, close: Bool = true) {
    busy = true
    Task {
      defer { busy = false }
      do {
        try await review.send(change)
        if close { dismiss() } else { retry += 1 }
      } catch { problem = explain(error) }
    }
  }
}
