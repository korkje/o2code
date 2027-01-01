import O2Core
import SwiftUI
import T3Kit

/// A comment or a review, written under the page so it can be read meanwhile (PullRequestComposer).
struct CommentBox: View {
  @Environment(Review.self) private var review
  @State private var typing = false
  @State private var busy = false
  @State private var problem: String?

  private var trimmed: String { review.message.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var reviewing: Bool { review.writing == .review || !review.permissions.allows("comment") }
  private var valid: Bool {
    guard !busy, !review.saving, review.message.utf16.count <= 65536 else { return false }
    guard reviewing else { return !trimmed.isEmpty }
    return !review.newer && review.permissions.verdicts.contains(review.verdict)
      && (review.verdict == "approve" || !trimmed.isEmpty || (!review.drafts.isEmpty && review.verdict != "request-changes"))
  }

  var body: some View {
    @Bindable var review = review
    let verdicts = review.permissions.verdicts
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        if review.permissions.allows("comment") && !verdicts.isEmpty {
          Picker("Composer Mode", selection: Binding(get: { review.writing ?? .comment }, set: { review.writing = $0 })) {
            Text("Comment").tag(Writing.comment)
            Text(review.drafts.isEmpty ? "Review" : "Review (\(review.drafts.count))").tag(Writing.review)
          }.pickerStyle(.segmented).labelsHidden().fixedSize()
        } else {
          Text(reviewing ? "Review Pull Request" : "Comment on Pull Request").font(.headline)
        }
        Spacer()
        Button("Close", systemImage: "xmark") { review.writing = nil }.labelStyle(.iconOnly).buttonStyle(.borderless)
          .help("Close. What you wrote is kept.")
      }
      if reviewing {
        Picker("Verdict", selection: $review.verdict) {
          ForEach(verdicts, id: \.self) { Text($0.human) }
        }.pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
        if review.verdict == "approve" && review.permissions.viewer.has("approvalAdvisory") {
          Text("Without write access, your approval is visible but doesn't count toward required reviews.")
            .font(.callout).foregroundStyle(.secondary)
        }
        drafts
      }
      MarkdownField(label: reviewing ? "Review summary" : "Comment", text: $review.message, height: 72, typing: $typing,
                    editable: !busy, fixed: true, submit: send, cancel: { review.writing = nil })
        .frame(height: 104)
      if review.message.utf16.count > 65536 { Text("Shorten the text to 65,536 characters.").font(.callout) }
      if let problem { Text(problem).font(.callout).textSelection(.enabled) }
      HStack {
        if !reviewing, let followUp = review.permissions.commentFollowUp {
          Button(followUp == "close" ? "Close with Comment" : "Reopen with Comment") { close(with: followUp) }.disabled(!valid)
        }
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        Button(title, action: send).buttonStyle(.borderedProminent).disabled(!valid).help("\(title) (⌘↩)")
      }.controlSize(.small)
    }
    .padding(12)
    .onAppear { if !verdicts.contains(review.verdict) { review.verdict = verdicts.first ?? "comment" } }
  }

  private var title: String {
    guard reviewing else { return "Comment" }
    return review.verdict == "comment" ? "Submit Review" : review.verdict.human
  }

  @ViewBuilder private var drafts: some View {
    if !review.drafts.isEmpty {
      ScrollView {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(Array(review.drafts.enumerated()), id: \.offset) { index, draft in
            HStack(alignment: .firstTextBaseline) {
              VStack(alignment: .leading) {
                Text(draft.text("path")).font(.caption.monospaced()).lineLimit(1).truncationMode(.head)
                Text(draft.text("body")).lineLimit(2)
              }
              Spacer()
              Button("Remove", systemImage: "minus.circle") { review.discardDraft(index) }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
          }
        }
      }.frame(maxHeight: 96)
    }
  }

  private func send() {
    guard valid else { return }
    let change: Change = reviewing ? .review(review.verdict, review.message, review.drafts) : .comment(review.message)
    run {
      try await review.send(change)
      (review.message, review.writing) = ("", nil)
    }
  }

  private func close(with action: String) {
    guard valid else { return }
    run {
      review.refusal = try await Change.comment(review.message, then: action) { try await review.send($0) }
      (review.message, review.writing) = ("", nil)
    }
  }

  private func run(_ work: @escaping () async throws -> Void) {
    (busy, problem) = (true, nil)
    Task {
      defer { busy = false }
      do { try await work() } catch { problem = explain(error) }
    }
  }
}

/// Approving in one click, asked again in place.
struct ApproveButton: View {
  @Environment(Review.self) private var review
  @State private var armed = false
  /// The commit approved here, until the host's answer says so.
  @State private var approved: String?
  @State private var busy = false

  var body: some View {
    let state = review.viewerReview
    if let state {
      // A started review is finished in the box, so one click never leaves it behind.
      if review.startedReview {
        Button("Finish Review") { review.write(.review) }
      } else if state == .approved || approved == review.data.text("headSha") {
        Label("You Approved", systemImage: "checkmark").foregroundStyle(.secondary).fixedSize()
      } else {
        Button(busy ? "Approving…" : armed ? "Confirm Approve?" : "Approve") {
          if armed { approve() } else { armed = true }
        }
        .disabled(busy || review.saving || review.newer)
        .help(review.permissions.viewer.has("approvalAdvisory")
          ? "Without write access, your approval is visible but doesn't count toward required reviews." : "Approve this pull request")
        .task(id: armed) {
          guard armed else { return }
          try? await Task.sleep(for: .seconds(4))
          if !Task.isCancelled { armed = false }
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestErrand)) { event in
          // A studio run presses it once, which only arms it.
          if event.object as? String == "approve" { armed = true }
        }
      }
    }
  }

  private func approve() {
    let head = review.data.text("headSha")
    (busy, armed) = (true, false)
    Task {
      defer { busy = false }
      do {
        try await review.send(.review("approve", "", []))
        approved = head
        review.refusal = nil
      } catch { review.refusal = "The review could not be submitted. \(explain(error))" }
    }
  }
}
