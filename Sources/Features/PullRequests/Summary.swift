import O2Core
import SwiftUI
import T3Kit

struct Summary: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  @AppStorage("pullRequests.mergeMethod") private var lastMethod = "merge"
  private var data: JSON { review.data }
  private var access: Permissions { review.permissions }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        HStack {
          Text(data["author"]?.text("login") ?? "Unknown author").bold()
          if let date = data["createdAt"]?.date { Ago(date) }
          Spacer()
          Text(data["changedFiles"]?.int == 1 ? "1 file" : "\(data["changedFiles"]?.int ?? 0) files").foregroundStyle(.secondary)
        }
        HStack {
          Text("\(data.text("headBranch")) → \(data.text("baseBranch"))").font(.system(.callout, design: .monospaced)).textSelection(.enabled)
          if !data.text("headBranch").isEmpty {
            Button("Copy Branch Name", systemImage: "doc.on.doc") { model.copy(data.text("headBranch")) }
              .labelStyle(.iconOnly).buttonStyle(.borderless).help("Copy Branch Name")
          }
        }
        breakdown
        metadata
        if !review.stack.items("layers").isEmpty {
          DisclosureGroup("Stack · \(review.stack.items("layers").count) layers") {
            ForEach(review.stack.items("layers"), id: \.self) { layer in
              if let ref = Request(review.ref.input.adding(["number": layer["number"] ?? .null]), server: review.ref.server) {
                Button("\(ref.label)  \(layer["title"]?.string ?? layer.text("headBranch")) · \(layer.stateLabel)") {
                  model.show(ref.panel)
                }.buttonStyle(.link).disabled(ref == review.ref)
              }
            }
            if let plan = review.stackPlan, review.data.text("state") == "open" {
              HStack { StackActions(method: review.method(lastMethod)) }
              if plan.blocked { Text("Every layer being merged must be open and ready for review.").foregroundStyle(.secondary) }
            }
          }
        }
        Divider()
        Fold("Description") {
          if data.text("body").isEmpty { Text("No description.").foregroundStyle(.secondary) }
          else { HostText(data.text("body")) }
          Reactions(item: review.activity)
        }
        if !review.linked.isEmpty {
          Text("Linked threads").font(.headline)
          ForEach(review.linked, id: \.self) { thread in
            Button(thread.text("title")) { model.destination = .thread(Ref(server: review.ref.server, id: thread.text("id"))) }
              .buttonStyle(.link)
          }
        }
        if let url = data.webURL {
          RunsAbout(input: ["subject": JSON(url.absoluteString), "pullRequest": review.ref.input.laid(under: ["host": JSON(review.ref.host)])])
        }
        Divider()
        checks
        Divider()
        Comments()
        if !review.extraErrors.isEmpty || review.activityError != nil {
          Text((review.extraErrors + [review.activityError].compactMap { $0 }).joined(separator: "\n")).foregroundStyle(.secondary)
          Button("Retry") { review.revision += 1 }
        }
      }.padding(16)
    }
  }

  @ViewBuilder private var breakdown: some View {
    let kinds = FileKind.rows(review.breakdown)
    if !kinds.isEmpty {
      Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 2) {
        ForEach(kinds, id: \.name) { kind in
          GridRow {
            Text(kind.name).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            Text("+\(kind.added)").foregroundStyle(.green)
            Text("−\(kind.removed)").foregroundStyle(.red)
          }.accessibilityElement(children: .ignore)
            .accessibilityLabel("\(kind.name): \(kind.added) additions, \(kind.removed) deletions")
        }
      }.font(.callout).monospacedDigit()
    }
  }

  @ViewBuilder private var metadata: some View {
    let reviewers = Activity.reviewers(activity: review.activity, requested: review.activity["reviewers"]?.array ?? data.items("reviewers"))
    VStack(alignment: .leading, spacing: 4) {
      heading("Reviewers", picking: .reviewers,
              allowed: access.viewer.has("requestReviewers") && access.host["reviewers"]?.has("request") == true)
      if reviewers.isEmpty { Text("None").foregroundStyle(.secondary) }
      ForEach(reviewers, id: \.self) { reviewer in
        HStack {
          StatusMark(state: reviewer.state.isEmpty ? "review-required" : reviewer.state.lowercased().replacingOccurrences(of: "_", with: "-"))
          Text(reviewer.login.isEmpty ? "Unknown author" : reviewer.login)
          Text((reviewer.state.isEmpty ? "Awaiting review" : Activity.verdict(reviewer.state))
            + (reviewer.outdated ? " · Earlier changes" : "")).foregroundStyle(.secondary)
        }
      }
    }
    VStack(alignment: .leading, spacing: 4) {
      heading("Labels", picking: .labels, allowed: access.allows("labels"))
      if data.items("labels").isEmpty { Text("None").foregroundStyle(.secondary) }
      else { LabelNames(labels: data.items("labels"), limit: 20) }
    }
    if let decision = data["reviewDecision"]?.string {
      HStack { StatusMark(state: decision); Text(decision.human) }
    }
    if data.text("state") == "open" {
      if data.text("mergeability") == "conflicting" {
        HStack {
          Label("Conflicts with the base branch", systemImage: "exclamationmark.triangle")
          Spacer()
          FixButton { review.hand(.conflicts, model: model) }
        }
      }
      if data.text("baseComparison") == "behind" { Label("Behind \(data.text("baseBranch"))", systemImage: "arrow.triangle.branch") }
      if data.has("autoMergeEnabled") { Text("Auto-merge enabled") }
      if let queue = data["mergeQueue"] { Text("Merge queue · \(queue.text("state").human)") }
    }
  }

  /// A section's title with its picker beside it, where the host lets it be changed.
  private func heading(_ title: String, picking: Picking, allowed: Bool) -> some View {
    HStack {
      Text(title).font(.headline)
      if allowed {
        Button("Edit \(title)", systemImage: "pencil") { review.picking = picking }
          .labelStyle(.iconOnly).buttonStyle(.borderless).help("Edit \(title)")
          .popover(isPresented: Binding(get: { review.picking == picking }, set: { if !$0 { review.picking = nil } })) {
            CandidatePicker(labels: picking == .labels).environment(review)
          }
      }
    }
  }

  @ViewBuilder private var checks: some View {
    let checks = data.items("checks")
    Fold("Checks", note: Activity.describe(checks: checks)) { list(checks) }
  }

  @ViewBuilder private func list(_ checks: [JSON]) -> some View {
    ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
      HStack(alignment: .firstTextBaseline) {
        StatusMark(state: check.text("status"))
        VStack(alignment: .leading) {
          Text(check.text("name"))
          Text(Activity.status(check: check) + (check.has("required") ? " · Required" : "")).font(.caption).foregroundStyle(.secondary)
          if let note = check["description"]?.string, !note.isEmpty { Text(note).font(.callout).textSelection(.enabled) }
        }
        Spacer()
        if Finding.fails(check) { FixButton { review.hand(.finding(.check(check)), model: model) } }
        if let url = check.webURL { Link("Logs", destination: url) }
      }
    }
  }
}

/// The split of the changed lines by what kind of file they are in (ChangeBreakdownGrid).
nonisolated struct FileKind: Equatable {
  let name: String
  let added: Int
  let removed: Int

  static func rows(_ breakdown: JSON) -> [FileKind] {
    ["code", "tests", "mocks", "generated", "docs"].compactMap { key in
      let added = breakdown[key]?["additions"]?.int ?? 0, removed = breakdown[key]?["deletions"]?.int ?? 0
      return added == 0 && removed == 0 ? nil : FileKind(name: key.capitalized, added: added, removed: removed)
    }
  }
}

/// A titled section that opens and closes, with its controls beside the title while open.
struct Fold<Actions: View, Content: View>: View {
  @Environment(Review.self) private var review
  let title: String
  let name: String
  var note = ""
  @ViewBuilder let content: Content
  @ViewBuilder let actions: Actions

  init(_ title: String, name: String? = nil, note: String = "",
       @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
    self.title = title
    self.name = name ?? title
    self.note = note
    self.content = content()
    self.actions = actions()
  }

  var body: some View {
    let open = !review.folded.contains(name)
    HStack {
      Button {
        if open { review.folded.insert(name) } else { review.folded.remove(name) }
      } label: {
        HStack {
          Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary)
            .rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
          Text(title).font(.headline)
          if !note.isEmpty { Text(note).foregroundStyle(.secondary) }
        }.contentShape(.rect)
      }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(.isHeader)
      Spacer()
      if open { actions }
    }
    if open { content }
  }
}

struct Guide: View {
  @Environment(Review.self) private var review
  var body: some View {
    if review.guide["guide"]?.object == nil && review.guide["run"]?.object == nil {
      ContentUnavailableView {
        Label("No Guide Yet", systemImage: "map")
      } description: {
        Text("A guide walks through this pull request in the order that explains it.")
      } actions: {
        Button("Write Guide") { review.writeGuide() }.disabled(review.saving)
      }
    } else { guide }
  }

  private var guide: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        if let run = review.guide["run"], !run.isNull {
          Text(run["detail"]?.string ?? "Writing guide…")
        }
        if let guide = review.guide["guide"], !guide.isNull {
          if guide["headSha"] != review.data["headSha"] { Text("This guide covers an earlier commit.").foregroundStyle(.secondary) }
          ForEach(guide.items("stops"), id: \.self) { stop in
            Text(stop.text("title")).font(.title3.bold())
            HostText(stop.text("summary"))
            if let attention = stop["attention"], !attention.isNull {
              Label("Look closely · \(attention.text("kind").human)", systemImage: "eye").bold()
              HostText(attention.text("note"))
            }
            ForEach(stop.items("excerpts") + stop.items("files") + stop.items("notes"), id: \.self) { item in
              Button(item.text("path") + ((item["start"]?.int ?? item["line"]?.int).map { " · \($0)" } ?? "")) {
                review.showFile(item.text("path"))
              }.buttonStyle(.link)
              forNote(item)
            }
            ForEach(stop.names("questions"), id: \.self) { Text($0).italic() }
            Divider()
          }
        }
      }.padding(16)
    }
  }

  @ViewBuilder private func forNote(_ item: JSON) -> some View {
    ForEach(["caption","note","title","body"], id: \.self) { key in
      if let text = item[key]?.string, !text.isEmpty { HostText(text) }
    }
  }
}

struct Commits: View {
  @Environment(Review.self) private var review
  var body: some View {
    let commits = review.activity.items("commits")
    if commits.isEmpty { ContentUnavailableView("No Commits", systemImage: "arrow.triangle.branch") }
    else {
      List(commits, id: \.self) { commit in
        Button { review.showFile(nil, commit: commit.text("oid")) } label: {
          VStack(alignment: .leading, spacing: 6) {
            Text(commit.text("messageHeadline")).font(.headline)
            Text(commit.items("authors").map { $0.text("login") }.joined(separator: ", "))
            HStack {
              Text(String(commit.text("oid").prefix(8))).monospaced()
              if let date = commit["committedDate"]?.date { Text(date, style: .date) }
              Spacer()
              if let added = commit["additions"]?.int { Counts(added: added, removed: commit["deletions"]?.int ?? 0).fixedSize() }
            }.foregroundStyle(.secondary)
          }.contentShape(.rect).padding(.vertical, 5)
        }.buttonStyle(.plain).disabled(!review.permissions.host.has("diff"))
      }
    }
  }
}
