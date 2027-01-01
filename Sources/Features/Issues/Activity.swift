import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The pull requests and threads an issue is tied to.
struct Related: View {
  @Environment(AppModel.self) private var model
  @Environment(IssueModel.self) private var issue

  var body: some View {
    let requests = issue.data.items("linkedPullRequests")
    if !requests.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        SectionTitle("Linked Pull Requests", section: "requests")
        ForEach(issue.isOpen("requests") ? requests : [], id: \.self) { request in
          Button {
            if let link = request.webURL { model.open(link: link) }
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Label(request.text("title"), systemImage: "arrow.triangle.pull").lineLimit(2)
              Text(describe(request)).font(.caption).foregroundStyle(.secondary).padding(.leading, 22)
            }.contentShape(.rect)
          }.buttonStyle(.plain).disabled(request.webURL == nil)
        }
      }
    }
    if !issue.linkedThreads.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        Text("Linked Threads").font(.headline).accessibilityAddTraits(.isHeader)
        ForEach(issue.linkedThreads, id: \.self) { linked in
          let ref = Ref(server: issue.ref.server, id: linked.text("id"))
          let open = model.server(ref.server)?.shell.threads[ref.id] != nil
          Button {
            model.destination = .thread(ref)
          } label: {
            HStack {
              Label(linked.text("title"), systemImage: "bubble.left").lineLimit(1)
              if linked["archivedAt"]?.string != nil { Text("Archived").font(.caption).foregroundStyle(.secondary) }
              else if linked.has("settled") { Text("Settled").font(.caption).foregroundStyle(.secondary) }
            }.contentShape(.rect)
          }.buttonStyle(.link).disabled(!open)
        }
      }
    }
  }

  private func describe(_ request: JSON) -> String {
    let own = request.text("repository").lowercased() == issue.ref.scope.lowercased()
    var parts = ["\(own ? "" : request.text("repository"))#\(request["number"]?.int ?? 0)"]
    parts.append(request.text("state") == "open" && request.has("isDraft") ? "Draft" : request.text("state").capitalized)
    if request.has("closesIssue") { parts.append("Closes this issue") }
    return parts.joined(separator: " · ")
  }
}

/// Comments and what happened, oldest first.
struct Activity: View {
  @Environment(IssueModel.self) private var issue

  private struct Entry: Identifiable {
    let id: String
    let date: Date
    let item: JSON
    let isComment: Bool
  }

  private var entries: [Entry] {
    let comments = issue.comments.map {
      Entry(id: "comment \($0.text("id"))", date: $0["createdAt"]?.date ?? .distantPast, item: $0, isComment: true)
    }
    let events = issue.data.items("events").map {
      Entry(id: "event \($0.text("id"))", date: $0["createdAt"]?.date ?? .distantPast, item: $0, isComment: false)
    }
    return (comments + events).sorted { $0.date < $1.date }
  }

  var body: some View {
    let entries = entries
    VStack(alignment: .leading, spacing: 12) {
      // Comments only, as T3 counts them, and all of them whether or not they are loaded yet.
      let comments = max(issue.data["commentCount"]?.int ?? 0, issue.comments.count)
      SectionTitle(comments == 0 ? "Activity" : "Activity (\(comments))", section: "activity")
      if !issue.isOpen("activity") {} else {
      if issue.older.cursor(for: issue.data) != nil {
        HStack {
          Button(issue.loadingOlder ? "Loading…" : "Load Older Comments") { Task { await issue.loadOlder() } }
            .disabled(issue.loadingOlder)
          if issue.olderFailed { Text("Comments could not be loaded.").font(.callout) }
        }
      }
      if issue.data.has("commentsUnavailable") { Text("Comments could not be loaded.").foregroundStyle(.secondary) }
      else if entries.isEmpty { Text("Nothing has happened here yet.").foregroundStyle(.secondary) }
      ForEach(entries) { entry in
        if entry.isComment { Comment(comment: entry.item) } else { Event(event: entry.item) }
      }
      }
    }
  }
}

private struct Comment: View {
  @Environment(AppModel.self) private var model
  @Environment(IssueModel.self) private var issue
  let comment: JSON

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Text(comment["author"]?["login"]?.string ?? "Deleted user").bold()
        if let date = comment["createdAt"]?.date { Ago(date) }
        if comment.has("internal") { Label("Internal note", systemImage: "lock").font(.caption).foregroundStyle(.secondary) }
        Spacer()
        if let link = comment.webURL {
          Button("Open Comment", systemImage: "arrow.up.right.square") { NSWorkspace.shared.open(link) }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Open comment in browser")
        }
      }
      Clipped(id: comment.text("id")) { HostText(comment.text("body")) }
      HStack {
        if comment["reactions"] != nil { Reactions(subject: comment.text("id"), reactions: comment.items("reactions")) }
        Spacer(minLength: 0)
        if issue.access.comment {
          Button("Quote Reply") { issue.quote(comment.text("body")) }.buttonStyle(.link).font(.callout)
        }
      }
    }
    .contextMenu {
      if issue.access.comment { Button("Quote Reply") { issue.quote(comment.text("body")) } }
      Button("Copy Text") { model.copy(comment.text("body")) }
    }
  }
}

private struct Event: View {
  @Environment(AppModel.self) private var model
  let event: JSON

  private var symbol: String {
    switch event.text("kind") {
    case "closed": "checkmark.circle"
    case "reopened": "smallcircle.filled.circle"
    case "labeled", "unlabeled": "tag"
    case "assigned", "unassigned": "person"
    case "renamed": "pencil"
    case "referenced": "link"
    default: "arrow.right.circle"
    }
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: symbol).frame(width: 16).accessibilityHidden(true)
      let actor = event["actor"]?["login"]?.string ?? "Someone"
      let date = (event["createdAt"]?.date ?? .now).formatted(.relative(presentation: .named))
      Text("\(Text(actor).bold()) \(Events.sentence(event.text("kind"), event["detail"]?.string)) \(date)")
        .fixedSize(horizontal: false, vertical: true)
      if let source = event["reference"], let link = source.webURL {
        Button("\(source.text("repository"))#\(source["number"]?.int ?? 0)") { model.open(link: link) }.buttonStyle(.link)
      }
    }.font(.callout).foregroundStyle(.secondary)
  }
}

struct Reactions: View {
  @Environment(IssueModel.self) private var issue
  /// The comment reacted to; nil is the issue itself.
  let subject: String?
  let reactions: [JSON]

  private static let symbols = ["👍", "👎", "😄", "🎉", "😕", "❤️", "🚀", "👀"]
  private static let keys = ["thumbs-up", "thumbs-down", "laugh", "hooray", "confused", "heart", "rocket", "eyes"]

  var body: some View {
    HStack {
      if issue.access.react {
        Menu("React", systemImage: "face.smiling") {
          ForEach(Self.keys.indices, id: \.self) { index in
            let key = Self.keys[index]
            let mine = reactions.contains { $0.text("content") == key && $0.has("viewerHasReacted") }
            Button("\(Self.symbols[index])  \(mine ? "Remove " : "")\(key.replacingOccurrences(of: "-", with: " ").capitalized)") {
              toggle(key, mine)
            }
          }
        }.labelStyle(.iconOnly).fixedSize().menuIndicator(.hidden)
      }
      ForEach(reactions, id: \.self) { reaction in
        let key = reaction.text("content")
        let mine = reaction.has("viewerHasReacted")
        Button("\(Self.keys.firstIndex(of: key).map { Self.symbols[$0] } ?? key) \(reaction["count"]?.int ?? 0)") { toggle(key, mine) }
          .disabled(!issue.access.react || !Self.keys.contains(key)).bold(mine)
          .help(reaction.items("actors").compactMap(\.string).joined(separator: ", "))
          .accessibilityLabel("\(key), \(reaction["count"]?.int ?? 0)\(mine ? ", including you" : "")")
      }
    }.buttonStyle(.borderless).disabled(issue.saving)
  }

  private func toggle(_ content: String, _ mine: Bool) {
    Task {
      await issue.write(
        "react", ["subjectId": JSON(subject), "content": JSON(content), "reacted": .bool(!mine)], failed: "The reaction could not be changed")
    }
  }
}

/// The new comment, kept until the tracker has it.
struct Composer: View {
  @Environment(IssueModel.self) private var issue

  var body: some View {
    let drafts = Drafts.shared
    let key = issue.draftKey
    let access = issue.access
    let draft = drafts[comment: key]
    if issue.data["capabilities"]?.has("comment") == true {
      if access.comment {
        VStack(alignment: .leading, spacing: 8) {
          Text("Add a Comment").font(.headline).accessibilityAddTraits(.isHeader)
          Writing(text: Binding(get: { draft.body }, set: { drafts[comment: key].body = $0 }), label: "Comment", height: 80, placeholder: "Leave a comment")
            .disabled(draft.posting)
            .onKeyPress(keys: [.return]) { press in
              guard press.modifiers.contains(.command) else { return .ignored }
              Task { await issue.comment() }
              return .handled
            }
          HStack {
            if issue.data["commentAudiences"] != nil {
              Picker("Audience", selection: Binding(get: { draft.audience }, set: { drafts[comment: key].audience = $0 })) {
                Text("Internal Note").tag("internal")
                Text("Reply to Customer").tag("public")
              }.labelsHidden().fixedSize().disabled(draft.posting)
            }
            Spacer()
            if draft.posting { ProgressView().controlSize(.small) }
            Button("Comment") { Task { await issue.comment() } }.help("Comment (⌘↩)")
              .disabled(draft.posting || issue.saving || draft.body.allSatisfy(\.isWhitespace) || draft.body.utf16.count > 65536)
          }
        }
      } else {
        Text(access.blocked ?? "You cannot comment here.").foregroundStyle(.secondary)
      }
    }
  }
}

/// A long comment shows its start until asked for the rest.
private struct Clipped<Content: View>: View {
  @Environment(IssueModel.self) private var issue
  let id: String
  @ViewBuilder let content: Content
  @State private var height = 0.0

  var body: some View {
    let open = issue.unclipped.contains(id)
    VStack(alignment: .leading, spacing: 6) {
      content.fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
        .frame(maxHeight: open ? nil : 240, alignment: .top)
        .clipped().contentShape(.rect)
      // A little over is shown whole rather than hidden behind a button.
      if height > 240 {
        Button(open ? "Show Less" : "Show Full Comment") {
          if open { issue.unclipped.remove(id) } else { issue.unclipped.insert(id) }
        }.buttonStyle(.link).font(.callout)
      }
    }
  }
}
