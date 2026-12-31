import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The line a comment is about, for what it suggests.
struct Commented: Equatable {
  var line: Int?
  /// Set in the diff, where the lines it would replace can be shown.
  var file: Patch?
  var row: Int?

  static func == (a: Commented, b: Commented) -> Bool { a.line == b.line && a.file?.id == b.file?.id && a.row == b.row }
}

extension EnvironmentValues {
  @Entry var commented = Commented()
}

/// What stands under one line of the diff: its conversations, pending comments and the one being written.
struct LineNotes: View {
  @Environment(Review.self) private var review
  let file: Patch
  let row: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(review.threads.filter { file.row(of: $0) == row }, id: \.identity) { thread in
        Conversation(thread: thread, card: true)
          .environment(\.commented, Commented(line: thread["line"]?.int, file: thread.has("isOutdated") ? nil : file, row: row))
      }
      ForEach(Array(review.drafts.enumerated()), id: \.offset) { index, draft in
        if file.row(ofDraft: draft) == row && review.composing?.replaces != index { PendingCard(index: index, draft: draft) }
      }
      if let composing = review.composing, file.row(ofDraft: composing.draft) == row { ComposerCard(composing: composing) }
    }
  }
}

extension JSON {
  /// What a thread stays the same view by, while its replies and state change.
  var identity: String { text("id") }
}

private struct CardBox: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(10).frame(maxWidth: .infinity, alignment: .leading)
      .background(.background.secondary, in: .rect(cornerRadius: 8))
  }
}

/// A text written in place, sent with its button or ⌘Return.
struct Writer: View {
  let label: String
  let action: String
  @Binding var text: String
  var second: (title: String, run: () -> Void)?
  let submit: () async throws -> Void
  let cancel: () -> Void
  @State private var busy = false
  @State private var problem: String?
  @FocusState private var typing: Bool

  private var valid: Bool { !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf16.count <= 65536 }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextEditor(text: $text).font(.body).scrollContentBackground(.hidden).padding(5)
        .background(.background, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
        .frame(height: 68).focused($typing).accessibilityLabel(label)
        .onExitCommand(perform: cancel)
      if text.utf16.count > 65536 { Text("Shorten the text to 65,536 characters.").font(.callout) }
      if let problem { Text(problem).font(.callout).textSelection(.enabled) }
      // Stacked where the card is narrow, as beside its other side of the diff.
      ViewThatFits(in: .horizontal) {
        HStack {
          if busy { ProgressView().controlSize(.small) }
          Spacer()
          cancelButton
          secondButton
          sendButton
        }
        VStack(alignment: .trailing) {
          if busy { ProgressView().controlSize(.small) }
          sendButton
          secondButton
          cancelButton
        }.frame(maxWidth: .infinity, alignment: .trailing)
      }.controlSize(.small).lineLimit(1)
    }.onAppear { typing = true }
  }

  private var cancelButton: some View { Button("Cancel", action: cancel).disabled(busy) }

  @ViewBuilder private var secondButton: some View {
    if let second { Button(second.title, action: second.run).disabled(!valid) }
  }

  private var sendButton: some View {
    // Only the field being typed in answers ⌘↩, so two open ones never both do.
    Button(action, action: send).buttonStyle(.borderedProminent).disabled(!valid).help("\(action) (⌘↩)")
      .keyboardShortcut(typing ? KeyboardShortcut(.return, modifiers: .command) : nil)
  }

  private func send() {
    busy = true
    problem = nil
    Task {
      defer { busy = false }
      do { try await submit() } catch { problem = "\(label) could not be sent. \(explain(error))" }
    }
  }
}

private struct PendingCard: View {
  @Environment(Review.self) private var review
  let index: Int
  let draft: JSON

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Label("Pending. Sent when you submit the review.", systemImage: "clock").foregroundStyle(.secondary)
        Spacer()
        Button("Edit Comment", systemImage: "pencil") {
          review.composing = Composing(draft: draft.adding(["body": .null]), text: draft.text("body"), replaces: index)
        }.help("Edit")
        Button("Discard Comment", systemImage: "trash") { review.discardDraft(index) }.help("Discard")
      }.labelStyle(.iconOnly).buttonStyle(.borderless).font(.callout)
      Text(draft.text("body")).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }.modifier(CardBox())
  }
}

private struct ComposerCard: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  let composing: Composing

  private var beside: Bool { if case .thread = model.destination { true } else { false } }

  var body: some View {
    let canReview = review.permissions.canCommentOnLines
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.callout).foregroundStyle(.secondary)
      Writer(
        label: "Comment", action: canReview ? "Add to Review" : "Add to Chat",
        text: Binding(get: { review.composing?.text ?? "" }, set: { review.composing?.text = $0 }),
        second: canReview && beside ? ("Add to Chat", { review.ask(about: composing, model: model) }) : nil,
        submit: { if canReview { review.keepComposed() } else { review.ask(about: composing, model: model) } },
        cancel: { review.composing = nil })
    }.modifier(CardBox())
  }

  private var title: String {
    let position = composing.draft["position"], start = composing.draft["startPosition"]
    func line(_ value: JSON?) -> Int? { value?["newLine"]?.int ?? value?["oldLine"]?.int }
    guard let last = line(position) else { return "Comment" }
    if let first = line(start), first != last { return "Comment on lines \(first)–\(last)" }
    return "Comment on line \(last)"
  }
}

/// One conversation, the same under its line in the diff as in the lists.
struct Conversation: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  @Environment(\.commented) private var commented
  let thread: JSON
  /// Off where a disclosure already names the file and its state.
  var headed = true
  /// In the diff, where it opens and closes by itself.
  var card = false
  @State private var more = [JSON]()
  @State private var cursor: String?
  @State private var loaded = false
  @State private var busy = false
  @State private var error: String?

  private var id: String { thread.text("id") }
  private var resolved: Bool { thread.has("isResolved") }
  private var dismissed: Bool { Activity.outcome(thread.items("comments").first?["reviewState"]?.string) == "dismissed" }
  private var open: Bool { !card || (review.expanded[id] ?? (!resolved && !dismissed)) }

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      if card { cardHeader }
      else if let path = thread["path"]?.string {
        Button(headed ? path + (thread["line"]?.int.map { " · \($0)" } ?? "") : "Show in Files") { review.showThread(thread) }
          .font(headed ? .caption.monospaced() : .callout).buttonStyle(.link)
      }
      if !card && headed && (resolved || thread.has("isOutdated")) {
        Text([resolved ? "Resolved" : nil, thread.has("isOutdated") ? "Outdated" : nil].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
      }
      if open { conversation }
    }
    .modifier(Framed(card: card, focused: review.focus == id))
    .environment(\.commented, commented.line == nil ? Commented(line: thread["line"]?.int) : commented)
  }

  private var cardHeader: some View {
    let comments = thread["commentCount"]?.int ?? thread.items("comments").count
    return Button { review.expanded[id] = !open } label: {
      HStack(spacing: 6) {
        Image(systemName: resolved ? "checkmark.circle.fill" : "bubble.left").foregroundStyle(resolved ? Color.green : .secondary)
        Text(resolved ? "Resolved" : "Open").fontWeight(.medium)
        Text("· \(comments) \(comments == 1 ? "comment" : "comments")").foregroundStyle(.secondary)
        if thread.has("isOutdated") { Text("· Outdated").foregroundStyle(.secondary) }
        if dismissed { Text("· Review dismissed").foregroundStyle(.secondary) }
        if !open, let author = thread.items("comments").first?["author"]?["login"]?.string { Text("· \(author)").foregroundStyle(.secondary).lineLimit(1) }
        Spacer(minLength: 4)
        Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
      }.font(.callout).contentShape(.rect)
    }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
  }

  @ViewBuilder private var conversation: some View {
    ForEach(thread.items("comments") + more, id: \.self) { item in
      Comment(item: item).padding(.leading, item == thread.items("comments").first ? 0 : 16)
    }
    if let next = loaded ? cursor : thread["nextCommentsCursor"]?.string {
      Button("Load More Replies") { Task { await fetch(next) } }.disabled(busy).buttonStyle(.link)
    }
    if let error { Text(error) }
    if review.replies[id] != nil {
      Writer(
        label: "Reply", action: "Reply",
        text: Binding(get: { review.replies[id] ?? "" }, set: { if review.replies[id] != nil { review.replies[id] = $0 } }),
        submit: {
          try await review.send(.reply(id, review.replies[id] ?? ""))
          review.replies[id] = nil
        },
        cancel: { review.replies[id] = nil })
    }
    // Icons alone where there is no room for the words.
    ViewThatFits(in: .horizontal) {
      actions
      actions.labelStyle(.iconOnly)
    }.buttonStyle(.borderless).font(.callout).lineLimit(1)
  }

  private var actions: some View {
    let access = review.permissions
    return HStack(spacing: 14) {
      if access.canReply && review.replies[id] == nil {
        Button("Reply…", systemImage: "arrowshape.turn.up.left") { review.replies[id] = "" }.help("Reply")
      }
      Button(isBeside ? "Fix" : "Fix in a Thread", systemImage: "hammer") { review.hand(.finding(.thread(whole)), model: model) }
        .disabled(review.preparing).help(isBeside ? "Fix in This Thread" : "Fix in a New Thread")
      if isBeside {
        Button("Add to Chat", systemImage: "plus.bubble") { review.addToChat(.thread(whole), model: model) }.help("Add to Chat")
      }
      Spacer(minLength: 0)
      if access.canResolve(thread) {
        Button(resolved ? "Unresolve" : "Resolve") {
          // What was open stays open, so it does not vanish under the reader.
          if card { review.expanded[id] = true }
          review.perform(.resolve(id, !resolved))
        }.disabled(review.saving)
      }
    }
  }

  private var isBeside: Bool { if case .thread = model.destination { true } else { false } }
  /// With every reply read so far.
  private var whole: JSON { thread.adding(["comments": .array(thread.items("comments") + more)]) }

  private func fetch(_ next: String) async {
    guard let connection = review.connection else { error = "This machine is offline."; return }
    busy = true
    defer { busy = false }
    do {
      let input = review.ref.input.adding(["threadId": JSON(id), "cursor": JSON(next)])
      let result = try await connection.call("pullRequests.threadComments", input)
      let seen = Set((thread.items("comments") + more).map { $0.text("id") })
      more += result.items("comments").filter { !seen.contains($0.text("id")) }
      cursor = result["nextCursor"]?.string
      error = nil
      loaded = true
    } catch { self.error = "More comments could not be loaded. \(explain(error))" }
  }

  private struct Framed: ViewModifier {
    let card: Bool
    let focused: Bool

    func body(content: Content) -> some View {
      if card {
        content.modifier(CardBox())
          .overlay(RoundedRectangle(cornerRadius: 8).stroke(.tint, lineWidth: 1.5).opacity(focused ? 1 : 0))
      } else {
        content.padding(.vertical, 7)
      }
    }
  }
}

struct Comment: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  let item: JSON
  var standalone = false

  private var isBeside: Bool { if case .thread = model.destination { true } else { false } }

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text(item["author"]?["login"]?.string ?? "Unknown author").bold().lineLimit(1)
        if let state = item["reviewState"]?.string { verdict(state) }
        if let date = item["createdAt"]?.date { Ago(date).lineLimit(1) }
        Spacer()
        if review.permissions.canEdit(comment: item) {
          Button("Edit Comment", systemImage: "pencil") { review.editor = .rewrite(item) }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        if let url = item.webURL {
          Button("Open Comment", systemImage: "arrow.up.right.square") { NSWorkspace.shared.open(url) }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
      }
      if standalone, let path = item["path"]?.string { Text(path).font(.caption.monospaced()) }
      if Activity.hasBody(item) { Clipped(id: item.text("id")) { RemarkText(source: item.text("body")) } }
      HStack(spacing: 14) {
        Reactions(item: item)
        if standalone && Activity.hasBody(item) {
          if review.permissions.allows("comment") {
            Button("Quote Reply") { review.editor = .quote(item.text("body")) }.buttonStyle(.link)
          }
          if Finding.fixes(item) {
            Button(isBeside ? "Fix" : "Fix in a Thread", systemImage: "hammer") { review.hand(.finding(.comment(item)), model: model) }
              .buttonStyle(.borderless).disabled(review.preparing)
          }
          if isBeside {
            Button("Add to Chat", systemImage: "plus.bubble") { review.addToChat(.comment(item), model: model) }.buttonStyle(.borderless)
          }
        }
      }.font(.callout)
    }.padding(.vertical, 5)
  }

  @ViewBuilder private func verdict(_ state: String) -> some View {
    switch Activity.outcome(state) {
    case "approved": Label(Activity.verdict(state), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
    case "changes-requested": Label(Activity.verdict(state), systemImage: "xmark.circle.fill").foregroundStyle(.red)
    default: Text(Activity.verdict(state)).foregroundStyle(.secondary)
    }
  }
}

/// A long comment shows its start until asked for the rest, as in T3.
struct Clipped<Content: View>: View {
  @Environment(Review.self) private var review
  let id: String
  @ViewBuilder let content: Content
  @State private var height = 0.0

  var body: some View {
    let open = review.unclipped.contains(id)
    VStack(alignment: .leading, spacing: 6) {
      content.fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
        .frame(maxHeight: open ? nil : 240, alignment: .top)
        .clipped().contentShape(.rect)
      // A little over is shown whole rather than hidden behind a button.
      if height > 240 {
        Button(open ? "Show Less" : "Show Full Comment") {
          if open { review.unclipped.remove(id) } else { review.unclipped.insert(id) }
        }.buttonStyle(.link).font(.callout)
      }
    }
  }
}

/// Markdown with each suggested change drawn as the diff it is.
struct RemarkText: View {
  let source: String

  var body: some View {
    let parts = Remark.parts(source)
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
        switch part {
        case .words(let text): HostText(text)
        case .suggestion(let lines, let above, let below): Suggestion(lines: lines, above: above, below: below)
        }
      }
    }
  }
}

private struct Suggestion: View {
  @Environment(\.commented) private var commented
  let lines: [String]
  let above: Int?
  let below: Int?

  var body: some View {
    let range = commented.file.flatMap { file in commented.row.flatMap { Remark.replaced(lines, above: above, below: below, in: file, row: $0) } }
    let old = range.flatMap { range in commented.file.map { file in range.filter { file.lines[$0].after != nil }.map { file.code($0) } } } ?? []
    // Indentation they all share only pushes the code into a second line.
    let indent = (old + lines).filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
    VStack(alignment: .leading, spacing: 4) {
      Text(caption(range)).font(.caption).foregroundStyle(.secondary)
      if !old.isEmpty || !lines.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(old.enumerated()), id: \.offset) { _, line in row("−", String(line.dropFirst(indent)), .red, "Removed") }
          ForEach(Array(lines.enumerated()), id: \.offset) { _, line in row("+", String(line.dropFirst(indent)), .green, "Added") }
        }.font(.system(.callout, design: .monospaced)).clipShape(.rect(cornerRadius: 6))
      }
    }
  }

  private func caption(_ range: ClosedRange<Int>?) -> String {
    let what = lines.isEmpty ? "Suggests removing" : "Suggested change to"
    if let range, let file = commented.file, let first = file.lines[range.lowerBound].after, let last = file.lines[range.upperBound].after {
      return first == last ? "\(what) line \(first)" : "\(what) lines \(first)–\(last)"
    }
    guard let line = commented.line else { return lines.isEmpty ? "Suggests removing lines" : "Suggested change" }
    return lines.isEmpty ? "Suggests removing line \(line)" : "Suggested change, ending at line \(line)"
  }

  private func row(_ sign: String, _ line: String, _ color: Color, _ said: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(sign).foregroundStyle(.secondary)
      Text(line).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 6).padding(.vertical, 1).background(color.opacity(0.14))
    .accessibilityElement(children: .ignore).accessibilityLabel("\(said): \(line)")
  }
}
