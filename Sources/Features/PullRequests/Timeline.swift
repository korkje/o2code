import O2Core
import SwiftUI
import T3Kit

struct Reactions: View {
  @Environment(Review.self) private var review
  let item: JSON
  private let symbols = ["👍","👎","😄","🎉","😕","❤️","🚀","👀"]
  private let keys = ["thumbs-up","thumbs-down","laugh","hooray","confused","heart","rocket","eyes"]

  private var allowed: Bool {
    let host = review.data.text("provider")
    if item["id"] == nil && host == "bitbucket-data-center" { return false }
    if item.text("kind") == "review" && ["gitcafe","gitlab","bitbucket-data-center"].contains(host) { return false }
    return review.permissions.host.has("reactions")
  }

  var body: some View {
    HStack {
      if allowed {
        Menu("React", systemImage: "face.smiling") {
          ForEach(keys.indices, id: \.self) { i in
            let selected = item.items("reactions").contains { $0.text("content") == keys[i] && $0.has("viewerHasReacted") }
            Button("\(symbols[i])  \(selected ? "Remove " : "")\(keys[i].human)") { toggle(keys[i], selected) }
          }
        }.labelStyle(.iconOnly).fixedSize().menuIndicator(.hidden)
      }
      if !item.items("reactions").isEmpty {
        ScrollView(.horizontal) {
          HStack {
            ForEach(item.items("reactions"), id: \.self) { reaction in
              let key = reaction.text("content")
              let selected = reaction.has("viewerHasReacted")
              Button("\(keys.firstIndex(of: key).map { symbols[$0] } ?? key) \(reaction["count"]?.int ?? 0)") {
                toggle(key, selected)
              }.disabled(!allowed || !keys.contains(key)).bold(selected)
                .help(reaction.names("actors").joined(separator: ", "))
            }
          }
        }
      }
    }.buttonStyle(.borderless).disabled(review.saving)
  }

  private func toggle(_ content: String, _ selected: Bool) {
    review.perform(.reaction(item["id"]?.string, content, !selected))
  }
}

/// "2 hours ago", still rather than counting, with the full date on hover.
struct Ago: View {
  let date: Date
  init(_ date: Date) { self.date = date }
  var body: some View {
    Text(date.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
      .help(date.formatted(date: .long, time: .shortened))
  }
}

private struct Order: View {
  @Binding var newest: Bool
  var body: some View {
    Button(newest ? "Newest First" : "Oldest First", systemImage: "arrow.up.arrow.down") { newest.toggle() }
      .help(newest ? "Show Oldest First" : "Show Newest First")
  }
}

struct Timeline: View {
  @Environment(Review.self) private var review
  @AppStorage("pullRequests.newestFirst") private var newest = true

  var body: some View {
    let items = Activity.timeline(detail: review.data, activity: review.activity)
    let rows = Activity.rows(newest ? items.reversed() : items)
    VStack(spacing: 0) {
      HStack {
        Text(summary).foregroundStyle(.secondary)
        Spacer()
        Order(newest: $newest)
      }.font(.callout).buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 6)
      if items.isEmpty { ContentUnavailableView("No Activity", systemImage: "bubble.left") }
      else {
        List {
          ForEach(rows, id: \.first?.id) { row in
            TimelineRow(row: row).padding(.vertical, 4)
          }
          Truncated()
        }.listStyle(.inset)
      }
    }
  }

  private var summary: String {
    let comments = review.activity["commentCount"]?.int ?? 0
    let commits = review.activity.items("commits").count
    return "\(comments) \(comments == 1 ? "comment" : "comments") · \(commits) \(commits == 1 ? "commit" : "commits")"
  }
}

private struct TimelineRow: View {
  @Environment(Review.self) private var review
  let row: [Activity.Item]

  var body: some View {
    if let item = row.first {
      switch item.kind {
      case .opened: event("\(item.value["author"]?.text("login") ?? "Someone") opened this pull request", "arrow.triangle.pull", item.at)
      case .merged: event("Pull request merged", "arrow.triangle.merge", item.at)
      case .closed: event("Pull request closed", "xmark.circle", item.at)
      case .commit: commit(item)
      case .thread: ThreadFold(thread: item.value)
      case .comment:
        if Activity.outcome(item.value["reviewState"]?.string) != nil { Comment(item: item.value) }
        else { Folded(items: row) }
      }
    }
  }

  private func event(_ title: String, _ image: String, _ date: Date) -> some View {
    HStack {
      Label(title, systemImage: image)
      Ago(date)
    }
  }

  private func commit(_ item: Activity.Item) -> some View {
    let commit = item.value
    return HStack(alignment: .firstTextBaseline) {
      Image(systemName: "smallcircle.filled.circle").foregroundStyle(.secondary).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(commit.text("messageHeadline"))
        HStack {
          Button("Commit " + item.id.prefix(7)) { review.showFile(nil, commit: item.id) }
            .buttonStyle(.link).disabled(!review.permissions.host.has("diff"))
          if let author = commit.items("authors").first?.text("login") { Text(author).foregroundStyle(.secondary) }
          Ago(item.at)
        }.font(.caption)
      }
    }
  }
}

/// Comments that follow each other, closed until asked for, as T3 shows them.
private struct Folded: View {
  let items: [Activity.Item]
  @State private var open = false

  var body: some View {
    let authors = Set(items.compactMap { $0.value["author"]?.text("login") })
    DisclosureGroup(isExpanded: $open) {
      ForEach(items) { Comment(item: $0.value, standalone: true) }
    } label: {
      HStack {
        Text("\(items.count) \(items.count == 1 ? "comment" : "comments")")
        Text(authors.count == 1 ? authors.first! : "\(authors.count) authors").foregroundStyle(.secondary)
        if let first = items.first { Ago(first.at) }
      }
    }
  }
}

/// A conversation on a line, open unless it has been settled.
private struct ThreadFold: View {
  let thread: JSON
  @State private var toggled: Bool?

  private var dismissed: Bool { Activity.outcome(thread.items("comments").first?["reviewState"]?.string) == "dismissed" }

  var body: some View {
    DisclosureGroup(isExpanded: Binding(get: { toggled ?? (!thread.has("isResolved") && !dismissed) }, set: { toggled = $0 })) {
      Conversation(thread: thread, headed: false)
    } label: {
      HStack {
        Text(thread["path"]?.string.map { $0 + (thread["line"]?.int.map { ":\($0)" } ?? "") } ?? "Overview")
          .font(.callout.monospaced()).lineLimit(1).truncationMode(.head)
        if thread.has("isResolved") { Label("Resolved", systemImage: "checkmark.circle").foregroundStyle(.green) }
        if dismissed { Text("Review dismissed").foregroundStyle(.secondary) }
        if thread.has("isOutdated") { Text("Outdated").foregroundStyle(.secondary) }
      }
    }
  }
}

private struct Truncated: View {
  @Environment(Review.self) private var review
  var body: some View {
    if review.activity.has("commentsTruncated") || review.activity.has("reviewThreadsTruncated") {
      VStack(alignment: .leading) {
        Text("This conversation is only partly loaded.").foregroundStyle(.secondary)
        if let url = review.data.webURL { Link("Read the Rest in the Browser", destination: url) }
      }
    }
  }
}

/// The comments on the summary, newest ten first, with bots and settled ones out of the way.
struct Comments: View {
  @Environment(Review.self) private var review
  @AppStorage("pullRequests.newestFirst") private var newest = true
  @AppStorage("pullRequests.botComments") private var bots = false
  @AppStorage("pullRequests.settledComments") private var resolved = false
  @State private var count = 10

  var body: some View {
    let all = Activity.conversation(review.activity)
    let filtered = Activity.shown(all, bots: bots, resolved: resolved, provider: review.data.text("provider"))
    let total = all.reduce(0) { $0 + Activity.comments(of: $1).count }
    let hidden = total - filtered.reduce(0) { $0 + Activity.comments(of: $1).count }
    let recent = Array(filtered.suffix(count))
    Fold("Comments (\(review.activity["commentCount"]?.int ?? total))", name: "Comments") {
      if review.activity.isNull {
        if review.activityError == nil { ProgressView().controlSize(.small) }
      } else if all.isEmpty {
        Text("No comments yet.").foregroundStyle(.secondary)
      } else if filtered.isEmpty {
        Text(hidden == 1 ? "The only comment is hidden by the filter." : "All \(hidden) comments are hidden by the filter.")
          .foregroundStyle(.secondary)
      } else {
        if !newest { older(filtered.count - recent.count) }
        ForEach(newest ? recent.reversed() : recent) { item in
          if item.kind == .thread { ThreadFold(thread: item.value) } else { Comment(item: item.value, standalone: true) }
        }
        if newest { older(filtered.count - recent.count) }
      }
      Truncated()
    } actions: {
      Menu(hidden > 0 ? "\(hidden) Hidden" : "Filter", systemImage: "line.3.horizontal.decrease") {
        Toggle("Bot Comments", isOn: $bots)
        Toggle("Resolved or Dismissed", isOn: $resolved)
      }.fixedSize().menuStyle(.borderlessButton)
      Order(newest: $newest).buttonStyle(.borderless)
    }
  }

  @ViewBuilder private func older(_ hidden: Int) -> some View {
    if hidden > 0 { Button("Show Older Comments (\(hidden))") { count += 10 } }
    else if count > 10 { Button("Show Only Recent Comments") { count = 10 } }
  }
}

private struct Comment: View {
  @Environment(Review.self) private var review
  let item: JSON
  var standalone = false
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text(item["author"]?["login"]?.string ?? "Unknown author").bold()
        if let state = item["reviewState"]?.string { verdict(state) }
        if let date = item["createdAt"]?.date { Ago(date) }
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
      if let path = item["path"]?.string { Text(path).font(.caption.monospaced()) }
      if Activity.hasBody(item) { HostText(item.text("body")) }
      HStack {
        Reactions(item: item)
        if standalone && review.permissions.allows("comment") && Activity.hasBody(item) {
          Button("Quote Reply") { review.editor = .quote(item.text("body")) }.buttonStyle(.link)
        }
      }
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

struct Conversation: View {
  @Environment(Review.self) private var review
  let thread: JSON
  /// Off where a disclosure already names the file and its state.
  var headed = true
  @State private var more = [JSON]()
  @State private var cursor: String?
  @State private var loaded = false
  @State private var busy = false
  @State private var error: String?
  var body: some View {
    let access = review.permissions
    let resolved = thread.has("isResolved")
    VStack(alignment: .leading, spacing: 7) {
      if let path = thread["path"]?.string {
        Button(headed ? path + (thread["line"]?.int.map { " · \($0)" } ?? "") : "Show in Files") { review.showFile(path) }
          .font(headed ? .caption.monospaced() : .callout).buttonStyle(.link)
      }
      if headed && (resolved || thread.has("isOutdated")) {
        Text(resolved ? "Resolved" : "Outdated").foregroundStyle(.secondary)
      }
      ForEach(thread.items("comments") + more, id: \.self) { item in
        Comment(item: item).padding(.leading, item == thread.items("comments").first ? 0 : 16)
      }
      if let next = loaded ? cursor : thread["nextCommentsCursor"]?.string {
        Button("Load More Replies") { Task { await fetch(next) } }.disabled(busy)
      }
      if let error { Text(error) }
      HStack {
        if access.host["review"]?.has("reply") == true && access.viewer.has("comment") {
          Button("Reply…") { review.editor = .reply(thread.text("id")) }
        }
        if access.host["review"]?.has("resolve") == true && (thread["canResolve"]?.bool ?? access.viewer.has("resolve")) {
          Button(resolved ? "Reopen" : "Resolve") { review.perform(.resolve(thread.text("id"), !resolved)) }
        }
      }.disabled(review.saving)
    }.padding(.vertical, 7)
  }

  private func fetch(_ next: String) async {
    guard let connection = review.connection else { error = "This machine is offline."; return }
    busy = true
    defer { busy = false }
    do {
      let input = review.ref.input.adding(["threadId": JSON(thread.text("id")), "cursor": JSON(next)])
      let result = try await connection.call("pullRequests.threadComments", input)
      more += result.items("comments")
      cursor = result["nextCursor"]?.string
      error = nil
      loaded = true
    } catch { self.error = explain(error) }
  }
}
