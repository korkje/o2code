import AppKit
import O2Core
import SwiftUI
import T3Kit

struct Detail: View {
  @Environment(AppModel.self) private var model
  @State private var issue: IssueModel
  var dismiss: (() -> Void)?
  @State private var revision = 0

  init(ref: IssueRef, dismiss: (() -> Void)? = nil) {
    _issue = State(initialValue: IssueModel(ref))
    self.dismiss = dismiss
  }

  private var server: Server? { model.server(issue.ref.server) }
  private var data: JSON { issue.data }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      if let server, server.isOffline, Tracking.shared.madeUp == nil { notice("\(server.name) is offline.") }
      if let failure = issue.failure {
        HStack {
          Text(failure).textSelection(.enabled)
          Button("Dismiss") { issue.failure = nil }
        }.font(.callout).padding(10)
      }
      if let problem = issue.problem, !data.isNull { notice("This issue could not be refreshed. \(problem)") }
      if data.isNull {
        unread.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { scroll in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
              heading.id("top")
              Description()
              Properties()
              Related()
              if let url = Web.url(issue.url) {
                RunsAbout(input: ["subject": JSON(url.absoluteString), "issue": issue.runsReference])
              }
              Activity()
              Composer().id("composer")
            }.padding(16).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
          }
          .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { event in
            let step = IssueStep(event)
            if step.what == "scroll" { scroll.scrollTo(step.argument == "top" ? "top" : "composer", anchor: step.argument == "top" ? .top : .bottom) }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .environment(issue)
    .environment(\.textHost, TextHost(
      page: issue.repositoryPage, server: issue.server, folder: issue.server?.project(issue.ref.project)?.path ?? "", repository: issue.ref.scope))
    .sheet(item: Binding(get: { issue.choosing }, set: { issue.choosing = $0 })) { ChooseSheet(kind: $0, issue: issue) }
    .environment(\.openURL, OpenURLAction { url in
      guard ["http", "https", "mailto"].contains(url.scheme) else { return .discarded }
      model.open(link: url)
      return .handled
    })
    .task(id: server.flatMap { $0.isOffline ? nil : $0.connection.map(ObjectIdentifier.init) }) {
      issue.server = server
      await issue.load()
    }
    .onChange(of: revision) { Task { await issue.load(refresh: true) } }
    .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { studio(IssueStep($0)) }
  }

  private var header: some View {
    HStack {
      if let dismiss { Button("Back to List", systemImage: "chevron.left", action: dismiss).labelStyle(.iconOnly).help("Back to list") }
      Text(Keys.display(issue.displayKey, scope: issue.ref.scope)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
      Spacer()
      if (issue.loading && !data.isNull) || issue.saving { ProgressView().controlSize(.small) }
      Button("Refresh", systemImage: "arrow.clockwise") { revision += 1 }.labelStyle(.iconOnly).help("Refresh")
      Menu("Actions", systemImage: "ellipsis") {
        if !data.isNull, issue.access.edit {
          Button("Edit Title", systemImage: "pencil") { Drafts.shared[edit: issue.draftKey].title = issue.title }
          Button("Edit Description", systemImage: "text.alignleft") { Drafts.shared[edit: issue.draftKey].body = data.text("body") }
          Divider()
        }
        IssueLinkItems(url: issue.url, key: issue.displayKey)
      }.labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().help("Actions")
    }.buttonStyle(.borderless).padding(12)
  }

  @ViewBuilder private var unread: some View {
    if issue.loading {
      ProgressView("Loading issue…")
    } else {
      ContentUnavailableView {
        Label(issue.outdated ? "Issues Unavailable" : "Couldn’t Load This Issue", systemImage: Page.issues.symbol)
      } description: {
        if issue.outdated, let server { Text("Update T3 Code on \(server.name) to read its issues.") }
        else { Text(issue.problem ?? "This machine is no longer connected.").textSelection(.enabled) }
      } actions: {
        Button("Try Again") { revision += 1 }
        if let link = Web.url(issue.url) { Button("Open in Browser") { NSWorkspace.shared.open(link) } }
        if issue.problem != nil { SetUp(kind: issue.ref.tracker) }
      }
    }
  }

  @ViewBuilder private var heading: some View {
    let drafts = Drafts.shared
    let key = issue.draftKey
    let access = issue.access
    VStack(alignment: .leading, spacing: 8) {
      if let title = drafts[edit: key].title {
        TextField("Title", text: Binding(get: { title }, set: { drafts[edit: key].title = $0 }))
          .textFieldStyle(.roundedBorder).accessibilityLabel("Title")
          .onSubmit { Task { await issue.saveEdit() } }
          .onExitCommand { drafts[edit: key].title = nil }
        HStack {
          Spacer()
          Button("Cancel") { drafts[edit: key].title = nil }
          Button("Save") { Task { await issue.saveEdit() } }.disabled(title.allSatisfy(\.isWhitespace) || issue.saving)
        }.controlSize(.small)
      } else {
        HStack(alignment: .firstTextBaseline) {
          Text(issue.title).font(.title3.bold()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          if access.edit {
            Button("Edit Title", systemImage: "pencil") { drafts[edit: key].title = issue.title }
              .labelStyle(.iconOnly).buttonStyle(.borderless).help("Edit title")
          }
        }
      }
      HStack {
        if access.states.isEmpty {
          StateLabel(state: issue.state).fontWeight(.medium)
        } else {
          Menu {
            ForEach(access.states, id: \.name) { state in
              Button(state.isOpen ? (issue.state.isOpen ? "Move to \(state.title)" : "Reopen as \(state.title)") : "Close as \(state.title)",
                     systemImage: state.symbol) { setState(state) }
            }
          } label: { StateLabel(state: issue.state) }
            .fixedSize().disabled(issue.saving).accessibilityLabel("State: \(issue.state.title)")
        }
        Spacer(minLength: 4)
        LinkButton()
        Button("Start Thread") {
          if let shown = Issue(data.adding(["projectId": JSON(issue.ref.project)]), server: issue.ref.server) {
            Handoff.start(shown, in: model)
          }
        }
      }.controlSize(.small)
      HStack(spacing: 4) {
        if let author = data["author"]?["login"]?.string { Text(author).bold() }
        if let opened = data["createdAt"]?.date {
          Text("opened")
          Ago(opened)
        }
        if let closed = data["closedAt"]?.date {
          Text("· closed")
          Ago(closed)
        }
        if access.blocked != nil { Text("· Read-only").help(access.blocked ?? "") }
      }.font(.callout).foregroundStyle(.secondary).lineLimit(1)
    }
  }

  private func setState(_ state: IssueState) {
    Task { await issue.write("setState", ["state": JSON(state.name)], failed: "The state could not be changed") }
  }

  private func notice(_ text: String) -> some View {
    HStack {
      Text(text).textSelection(.enabled)
      Button("Retry") { revision += 1 }
    }.font(.callout).padding(10)
  }

  // The state menu, the pickers and typing can't be reached in a test run, so they are asked for by name.
  private func studio(_ step: IssueStep) {
    let drafts = Drafts.shared
    switch step.what {
    case "move":
      if let state = issue.access.states.first(where: { $0.name == step.argument }) { setState(state) }
    case "edit-title": drafts[edit: issue.draftKey].title = step.argument.isEmpty ? issue.title : step.argument
    case "edit-body": drafts[edit: issue.draftKey].body = step.argument.isEmpty ? data.text("body") : step.argument
    case "save": Task { await issue.saveEdit() }
    case "cancel": drafts[edit: issue.draftKey] = Drafts.Edit()
    case "fold": issue.fold(step.argument)
    case "type": drafts[comment: issue.draftKey].body = step.argument
    case "comment": Task { await issue.comment() }
    case "quote": if let first = issue.comments.first { issue.quote(first.text("body")) }
    case "react": Task { await issue.write("react", ["content": JSON(step.argument), "reacted": true], failed: "The reaction could not be added") }
    case "older": Task { await issue.loadOlder() }
    case "choose": issue.choosing = IssueModel.Choosing(rawValue: step.argument.capitalized)
    case "detail":
      print(
        "[\(step.argument)]", issue.displayKey, issue.state.name, "|", issue.title, "| labels", issue.labels.map(\.name), "| assignees",
        issue.assignees.map(\.login), "| comments", issue.comments.count, "| draft", drafts[comment: issue.draftKey].body.debugDescription,
        "| states", issue.access.states.map(\.name), "| failure", issue.failure ?? "none", "| problem", issue.problem ?? "none",
        "| linked", issue.linkedThreads.count)
    default: break
    }
  }
}

private struct Description: View {
  @Environment(IssueModel.self) private var issue

  var body: some View {
    let drafts = Drafts.shared
    let key = issue.draftKey
    let text = issue.data.text("body")
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        SectionTitle("Description", section: "description")
        Spacer()
        if issue.access.edit && drafts[edit: key].body == nil && issue.isOpen("description") {
          Button("Edit Description", systemImage: "pencil") { drafts[edit: key].body = text }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Edit description")
        }
      }
      if let edited = drafts[edit: key].body {
        Writing(text: Binding(get: { edited }, set: { drafts[edit: key].body = $0 }), label: "Description")
        HStack {
          Spacer()
          Button("Cancel") { drafts[edit: key].body = nil }.keyboardShortcut(.cancelAction)
          Button("Save") { Task { await issue.saveEdit() } }.disabled(issue.saving || edited.utf16.count > 65536)
        }.controlSize(.small)
      } else if issue.isOpen("description") {
        if text.allSatisfy(\.isWhitespace) { Text("No description provided.").foregroundStyle(.secondary) }
        else { HostText(text) }
        if issue.data["reactions"] != nil { Reactions(subject: nil, reactions: issue.data.items("reactions")) }
      }
    }
  }
}

/// A heading that folds its section away.
struct SectionTitle: View {
  @Environment(IssueModel.self) private var issue
  let title: String
  let section: String
  init(_ title: String, section: String) { (self.title, self.section) = (title, section) }

  var body: some View {
    let open = issue.isOpen(section)
    Button { issue.fold(section) } label: {
      HStack(spacing: 6) {
        Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary)
          .rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
        Text(title).font(.headline)
      }.contentShape(.rect)
    }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed").accessibilityAddTraits(.isHeader)
  }
}

/// The box Markdown is written in.
struct Writing: View {
  @Binding var text: String
  let label: String
  var height = 120.0
  var placeholder: String?

  var body: some View {
    TextEditor(text: $text).font(.body).scrollContentBackground(.hidden).padding(6)
      .overlay(alignment: .topLeading) {
        if text.isEmpty { Text(placeholder ?? label).foregroundStyle(.placeholder).padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false).accessibilityHidden(true) }
      }
      .background(.background, in: .rect(cornerRadius: 6))
      .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
      .frame(minHeight: height, maxHeight: max(height, 260))
      .accessibilityLabel(label)
    if text.utf16.count > 65536 { Text("Shorten the text to 65,536 characters.").font(.callout) }
  }
}
