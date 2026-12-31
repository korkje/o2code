import O2Core
import SwiftUI
import T3Kit

/// Labels and assignees, with the pickers that change them.
struct Properties: View {
  @Environment(IssueModel.self) private var issue

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      row(.labels, "tag", issue.labels.map(\.name), may: issue.access.labels, capable: "labels")
      row(.assignees, "person", issue.assignees.map(\.login), may: issue.access.assignees, capable: "assignees")
    }
  }

  @ViewBuilder private func row(_ kind: IssueModel.Choosing, _ symbol: String, _ values: [String], may: Bool, capable: String) -> some View {
    if issue.data["capabilities"]?.has(capable) == true || !values.isEmpty {
      HStack(alignment: .firstTextBaseline) {
        Label(kind.rawValue, systemImage: symbol).font(.headline).frame(width: 120, alignment: .leading)
        Text(values.isEmpty ? "None" : values.joined(separator: ", ")).foregroundStyle(values.isEmpty ? .secondary : .primary)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 4)
        if issue.data["capabilities"]?.has(capable) == true {
          Button("Change \(kind.rawValue)", systemImage: "gearshape") { issue.choosing = kind }
            .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!may || issue.saving)
            .help(may ? "Change \(capable)" : "Changing \(capable) needs more access on this tracker.")
        }
      }
    }
  }
}

/// The sheet that changes an open issue's labels or assignees. Closing it writes the picks once.
struct ChooseSheet: View {
  let kind: IssueModel.Choosing
  let issue: IssueModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(kind.rawValue).font(.title2.bold())
      Text(Keys.display(issue.displayKey, scope: issue.ref.scope)).foregroundStyle(.secondary)
      CandidatePicker(
        kind: kind, ref: issue.ref, server: issue.server,
        held: kind == .labels ? issue.labels.map(\.name) : issue.assignees.map(\.login),
        picks: Binding(get: { issue.picks }, set: { issue.picks = $0 }))
      HStack {
        Spacer()
        Button("Done") { done() }.keyboardShortcut(.cancelAction)
      }
    }
    .padding(20).frame(width: 460)
    .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { event in
      if IssueStep(event).what == "done" { done() }
    }
  }

  private func done() {
    issue.choosing = nil
    issue.writePicks(kind)
  }
}

/// Who and what can be put on an issue in one repository or team.
struct CandidatePicker: View {
  let kind: IssueModel.Choosing
  /// The issue, or for a new one just its repository or team.
  let ref: IssueRef
  let server: Server?
  /// What the issue has now: label names, or the logins of those assigned.
  let held: [String]
  @Binding var picks: Picks
  @State private var search = ""
  @State private var labels = [IssueLabel]()
  @State private var people = [Person]()
  @State private var found = [Person]()
  @State private var searches = false
  @State private var truncated = false
  @State private var loading = true
  @State private var problem: String?
  @State private var retry = 0

  private var isLabels: Bool { kind == .labels }

  private var rows: [(id: String, title: String, note: String, held: String?)] {
    if isLabels {
      return Candidates.labels(labels, matching: search).map { label in
        (label.name, label.name, label.description ?? "", held.contains(label.name) ? label.name : nil)
      }
    }
    return Candidates.people(people, searched: found, matching: search).map { person in
      (person.id, person.login, person.name ?? "", held.first { $0.lowercased() == person.login.lowercased() })
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("Search", text: $search).textFieldStyle(.roundedBorder).accessibilityLabel("Search \(kind.rawValue.lowercased())")
      let rows = rows
      List(rows, id: \.id) { row in
        let chosen = picks.includes(row.id, held: row.held)
        Button {
          picks.toggle(row.id, held: row.held)
        } label: {
          HStack {
            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
            Text(row.title)
            Text(row.note).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
          }.contentShape(.rect)
        }.buttonStyle(.plain).accessibilityValue(chosen ? "Selected" : "Unselected")
      }.frame(height: 230)
      if loading { ProgressView().controlSize(.small) }
      else if let problem {
        Text(isLabels ? "The labels could not be read. \(problem)" : "The people could not be read. \(problem)").textSelection(.enabled)
        Button("Retry") { retry += 1 }
      } else if rows.isEmpty {
        let none = isLabels ? labels.isEmpty : people.isEmpty
        Text(none && search.isEmpty
          ? (isLabels ? "This tracker has no labels." : "Nobody can be assigned here.")
          : (isLabels ? "No label matches that." : "Nobody matches that."))
      }
      if truncated { Text(isLabels ? "More labels exist than are listed here." : "More people exist than are listed here.").foregroundStyle(.secondary) }
    }
    .task(id: retry) { await load() }
    .task(id: search) { await searchPeople() }
    .onReceive(NotificationCenter.default.publisher(for: .issueStep)) { event in
      let step = IssueStep(event)
      if step.what == "pick", let row = rows.first(where: { $0.title == step.argument }) { picks.toggle(row.id, held: row.held) }
    }
  }

  private func load() async {
    loading = true
    defer { if !Task.isCancelled { loading = false } }
    do {
      let result = try await Tracking.shared.call("issues.candidates", ref.scopeInput, on: server)
      try Task.checkCancellation()
      labels = result.items("labels").compactMap(IssueLabel.init)
      people = result.items("assignees").compactMap(Person.init)
      searches = result.has("assigneeSearch")
      truncated = result.has("truncated")
      problem = nil
    } catch { if !Task.isCancelled { problem = explain(error) } }
  }

  /// Some trackers find people past the ones listed, by email too.
  private func searchPeople() async {
    let query = search.trimmingCharacters(in: .whitespaces)
    found = []
    guard !isLabels, searches, !query.isEmpty, query.utf16.count <= 320 else { return }
    do {
      try await Task.sleep(for: .milliseconds(250))
      let result = try await Tracking.shared.call("issues.candidates", ref.scopeInput.adding(["query": JSON(query)]), on: server)
      try Task.checkCancellation()
      found = result.items("assignees").compactMap(Person.init)
    } catch {}
  }
}
