import AppKit
import O2Core
import SwiftUI
import T3Kit

struct NewIssueSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var list = IssueList()
  @State private var templates: JSON = .null
  @State private var choosing: IssueModel.Choosing?
  @State private var picks = Picks()
  @State private var problem: String?
  @State private var busy = false
  @State private var confirm = false

  /// A repository or team issues can be opened in.
  private struct Place: Hashable {
    var server: String
    var ref: IssueRef
    var tracker: Tracker
    var id: String { "\(server) \(ref.project) \(ref.tracker) \(ref.host) \(ref.scope)" }
    var title: String { "\(tracker.name) · \(ref.scope)" }
  }

  private var drafts: Drafts { Drafts.shared }
  private var draft: Drafts.New { drafts.new }

  private var places: [Place] {
    Listing.filterScopes(list.held, projects: IssueList.projects(model.servers)).compactMap { server, scope in
      guard let tracker = list.trackers.first(where: { $0.kind == scope.tracker && $0.host.lowercased() == scope.host.lowercased() }),
        tracker.capabilities.has("create") else { return nil }
      let ref = IssueRef(server: server, project: scope.project, tracker: scope.tracker, host: scope.host, scope: scope.scope, key: "-")
      return Place(server: server, ref: ref, tracker: tracker)
    }
  }
  private var place: Place? { places.first { $0.id == draft.project } ?? places.first }
  private var requiresTemplate: Bool { templates["blankIssuesEnabled"]?.bool == false && !templates.items("templates").isEmpty }
  private var valid: Bool {
    !busy && place != nil && !draft.title.allSatisfy(\.isWhitespace) && draft.title.utf16.count <= 1024 && draft.body.utf16.count <= 65536
  }

  private func field<Value>(_ path: WritableKeyPath<Drafts.New, Value>) -> Binding<Value> {
    Binding(get: { drafts.new[keyPath: path] }, set: { drafts.new[keyPath: path] = $0 })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      // Labels and people are picked in place: a sheet on a sheet is one too many.
      if let choosing, let place { picker(choosing, place) } else { compose }
    }
    .padding(20).frame(width: 460).interactiveDismissDisabled(busy)
    .confirmationDialog("Create an issue in \(place?.ref.scope ?? "")?", isPresented: $confirm, titleVisibility: .visible) {
      Button("Create Issue") { create() }
    }
    .task { await list.load(Filters(), servers: model.servers, refresh: false) }
    .task(id: place?.id) {
      templates = .null
      guard let place else { return }
      let found = try? await Tracking.shared.call("issues.templates", place.ref.scopeInput, on: model.server(place.server))
      if !Task.isCancelled { templates = found ?? .null }
    }
    .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { studio(IssueStep($0)) }
  }

  @ViewBuilder private var compose: some View {
    Text("New Issue").font(.title2.bold())
    if list.loading && places.isEmpty {
      ProgressView("Loading repositories…").frame(maxWidth: .infinity, minHeight: 120)
    } else if let place {
      form(place)
    } else {
      Text(list.failures.values.first ?? "No repository or team here lets you open issues.").textSelection(.enabled)
    }
    if let problem { Text(problem).textSelection(.enabled) }
    HStack {
      if busy { ProgressView().controlSize(.small) }
      if !draft.isEmpty { Button("Discard Draft") { drafts.new = Drafts.New() }.disabled(busy) }
      Spacer()
      Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
      Button("Create Issue") { confirm = true }.keyboardShortcut(.defaultAction).disabled(!valid)
    }
  }

  @ViewBuilder private func picker(_ kind: IssueModel.Choosing, _ place: Place) -> some View {
    Text(kind.rawValue).font(.title2.bold())
    Text(place.title).foregroundStyle(.secondary)
    // Nothing is on a new issue yet, so what the draft holds counts as picked.
    CandidatePicker(
      kind: kind, ref: place.ref, server: model.server(place.server), held: kind == .labels ? draft.labels : draft.assignees, picks: $picks)
    HStack {
      Spacer()
      Button("Done") { done(kind) }.keyboardShortcut(.cancelAction)
    }
  }

  @ViewBuilder private func form(_ place: Place) -> some View {
    Picker("Repository", selection: Binding(get: { place.id }, set: { chosen in
      // Labels and people belong to one repository.
      drafts.new.project = chosen
      drafts.new.labels = []
      drafts.new.assignees = []
    })) {
      ForEach(places, id: \.id) { place in
        Text(model.servers.count > 1 ? "\(place.title) · \(model.server(place.server)?.name ?? "")" : place.title).tag(place.id)
      }
    }
    let offered = templates.items("templates")
    if !offered.isEmpty {
      Menu(requiresTemplate ? "Choose a Template" : "Use a Template") {
        ForEach(offered, id: \.self) { template in
          Button(template.text("name")) { use(template) }
        }
      }.fixedSize()
    }
    ForEach(templates.items("externalTemplates"), id: \.self) { template in
      if let link = template.webURL { Link(template.text("name"), destination: link).help(template.text("about")) }
    }
    TextField("Title", text: field(\.title)).textFieldStyle(.roundedBorder)
    Writing(text: field(\.body), label: "Description", height: 140)
    HStack {
      ForEach([IssueModel.Choosing.labels, .assignees]) { kind in
        if place.tracker.capabilities.has(kind.rawValue.lowercased()) {
          Button("\(kind.rawValue)…") {
            picks = Picks()
            choosing = kind
          }
        }
      }
    }
    if !draft.labels.isEmpty { Text("Labels: \(draft.labels.joined(separator: ", "))").font(.callout) }
    if !draft.assignees.isEmpty { Text("Assignees: \(draft.assignees.joined(separator: ", "))").font(.callout) }
  }

  private func done(_ kind: IssueModel.Choosing) {
    choosing = nil
    if kind == .labels { drafts.new.labels = picks.write(held: draft.labels) ?? draft.labels }
    else { drafts.new.assignees = picks.write(held: draft.assignees) ?? draft.assignees }
    picks = Picks()
  }

  private func use(_ template: JSON) {
    var new = drafts.new
    // What has been written is kept; the template goes after it.
    if new.title.isEmpty { new.title = template.text("title") }
    if !new.body.contains(template.text("body")) { new.body = [new.body, template.text("body")].filter { !$0.isEmpty }.joined(separator: "\n\n") }
    new.labels = Array(Set(new.labels + template.items("labels").compactMap(\.string))).sorted()
    new.assignees = Array(Set(new.assignees + template.items("assignees").compactMap(\.string))).sorted()
    drafts.new = new
  }

  private func create() {
    guard valid, let place else { return }
    guard !requiresTemplate || !draft.body.isEmpty else {
      problem = "This repository asks for one of its templates."
      return
    }
    busy = true
    let draft = draft
    Task {
      defer { busy = false }
      do {
        let input = place.ref.scopeInput.adding([
          "title": JSON(draft.title.trimmingCharacters(in: .whitespacesAndNewlines)), "body": JSON(draft.body),
          "labels": .array(draft.labels.map { JSON($0) }), "assignees": .array(draft.assignees.map { JSON($0) }),
        ])
        let result = try await Tracking.shared.call("issues.create", input, on: model.server(place.server))
        drafts.new = Drafts.New()
        Tracking.shared.generation += 1
        dismiss()
        let ref = IssueRef(
          server: place.server, project: place.ref.project, tracker: place.ref.tracker, host: place.ref.host, scope: place.ref.scope,
          key: result.text("key"))
        Known.shared.add(ref, url: result.text("url"), displayKey: result.text("displayKey"), title: draft.title)
        model.show(Panel(.issue, ref.panelValue, title: result.text("displayKey")))
      } catch { problem = "The issue could not be created. \(explain(error))" }
    }
  }

  // Buttons, menus and the confirmation can't be reached in a test run, so they are asked for by name.
  private func studio(_ step: IssueStep) {
    switch step.what {
    case "new-title": drafts.new.title = step.argument
    case "new-body": drafts.new.body = step.argument
    case "new-choose": choosing = IssueModel.Choosing(rawValue: step.argument.capitalized)
    case "new-done": if let choosing { done(choosing) }
    case "template": if let template = templates.items("templates").first(where: { $0.text("name") == step.argument }) { use(template) }
    case "create": create()
    case "dismiss": dismiss()
    default: break
    }
  }
}
