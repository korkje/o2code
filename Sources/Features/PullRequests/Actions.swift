import O2Core
import SwiftUI
import T3Kit

/// The one thing to offer first for a pull request (resolvePullRequestPrimaryControl).
nonisolated enum Primary: Equatable { case resolve, ready, merge, autoMerge, armed }

nonisolated extension Permissions {
  /// canPerformPullRequestAction in T3's client runtime.
  func can(_ action: String) -> Bool {
    guard host.names("actions").contains(action), viewer.names("actions").contains(action) else { return false }
    let state = detail.text("state")
    switch action {
    case "reopen": return state == "closed"
    case "revert": return state == "merged"
    case "delete-branch": return state != "open" && host.has("deleteBranch")
    default: break
    }
    guard state == "open" else { return false }
    let mergeable = !detail.has("isDraft") && detail.text("mergeability") != "conflicting" && !merges.isEmpty
    switch action {
    case "update-branch": return detail.text("baseComparison") == "behind" && detail.text("mergeability") == "mergeable" && !updates.isEmpty
    case "approve-workflows": return (detail["workflowApprovalsRequired"]?.int ?? 0) > 0
    case "ready": return detail.has("isDraft")
    case "draft": return !detail.has("isDraft")
    case "merge": return mergeable
    case "enable-auto-merge": return mergeable && detail["autoMergeEnabled"]?.bool == false
    case "disable-auto-merge": return detail.has("autoMergeEnabled")
    case "close": return true
    default: return false
    }
  }

  /// What a comment can be sent together with.
  var commentFollowUp: String? { can("close") ? "close" : can("reopen") ? "reopen" : nil }

  var actsOnStacks: Bool { host.has("stacks") && host.has("stackActions") }

  var checksState: String? {
    let states = Set(detail.items("checks").map { $0.text("status") })
    if states.contains("failure") || states.contains("cancelled") { return "failing" }
    if states.contains("pending") || states.contains("action-required") { return "pending" }
    return states.contains("success") ? "passing" : nil
  }

  /// With `stacked`, merging belongs to the stack, so it is not offered for this one alone.
  func primary(stacked: Bool = false) -> Primary? {
    guard detail.text("state") == "open" else { return nil }
    if detail.text("mergeability") == "conflicting" { return .resolve }
    if detail.has("isDraft") { return can("ready") ? .ready : nil }
    if detail.has("autoMergeEnabled") { return .armed }
    if merges.isEmpty || stacked { return nil }
    if detail["autoMergeEnabled"]?.bool == false, let checks = checksState, checks != "passing", can("enable-auto-merge") { return .autoMerge }
    return can("merge") ? .merge : nil
  }

  var editsMaintainerAccess: Bool {
    detail.text("state") == "open" && host["edit"]?.has("maintainerEdits") == true && viewer.has("maintainerEdits")
      && detail["maintainerCanModify"]?.bool != nil
  }

  func canEdit(comment: JSON) -> Bool {
    guard host["edit"]?.has("comment") == true, ["issue-comment", "review-comment"].contains(comment.text("kind")) else { return false }
    if let allowed = comment["canEdit"]?.bool { return allowed }
    let viewer = detail.text("viewer").lowercased()
    return !viewer.isEmpty && viewer == comment["author"]?.text("login").lowercased()
  }

  static func mergeName(_ method: String) -> String {
    ["squash": "Squash and Merge", "rebase": "Rebase and Merge", "fast-forward": "Fast-Forward Merge"][method] ?? "Merge Pull Request"
  }

  /// What a refused action is called and, where the host gave no reason, what to check.
  static func failure(_ action: String, _ reason: String) -> String {
    let (title, hint): (String, String) = switch action {
    case "merge": ("Could not merge", "The host refused the merge. Check that you have write access, that the checks it requires have passed, and that the branch is not conflicting.")
    case "ready": ("Could not mark ready for review", "The host refused it. Check that you have write access to this repository.")
    case "draft": ("Could not convert to draft", "The host refused it. Check that you have write access to this repository.")
    case "close": ("Could not close", "The host refused it. Check that you have write access, or that you opened it.")
    case "reopen": ("Could not reopen", "The host refused it. Check that you have write access, and that the branch still exists.")
    case "update-branch": ("Could not update this branch", "The host refused it. Check that you have write access to the branch (a fork branch also needs its author to allow edits from maintainers), and that it does not conflict with the base.")
    case "enable-auto-merge": ("Could not turn on auto-merge", "The host refused it. Check that this repository allows auto-merge, that you have write access, and that there is something left for it to wait on.")
    case "disable-auto-merge": ("Could not turn off auto-merge", "The host refused it. Check that you have write access, and that the merge has not already happened.")
    case "revert": ("Could not open a revert pull request", "The host refused it. Check that you have write access and that this pull request was merged on the host.")
    case "delete-branch": ("Could not delete this branch", "The host refused it. Check that you have write access to the source repository and that the branch has not moved since this page loaded.")
    case "approve-workflows": ("Could not approve workflows", "The host refused it. Check that you have Actions write access and that these workflow runs are still awaiting approval.")
    case "merge-stack": ("Could not merge the stack", "The host refused the merge. Check that you have write access, that the checks it requires have passed, and that the branch is not conflicting.")
    case "rebase-stack": ("Could not rebase the stack", "The host refused the rebase. A rebase stops at the first commit that does not apply cleanly.")
    case "auto-merge-stack": ("Could not enable stack auto-merge", "The host refused it. Check that this repository allows auto-merge and that you have write access.")
    default: ("That didn’t work", "Try again.")
    }
    let said = reason.replacing(/^(?i:pull request|issue) operation \w+ failed:\s*/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    let noise = said.isEmpty || said.wholeMatch(of: /(?i)(github|gitlab)?\s*(cli|api)?\s*(command\s*)?failed\.?|exited? with (code|status) \d+\.?|unknown error\.?/) != nil
    let text = noise ? hint : said.count <= 320 ? said : said.prefix(319).trimmingCharacters(in: .whitespaces) + "…"
    return "\(title). \(text)"
  }
}

/// What can be done to a whole stack from one of its layers (PullRequestStackMenu).
nonisolated struct StackPlan: Equatable {
  let number: Int
  /// The pull request being looked at, and the unmerged layers up to it.
  let layer: Int
  let merging: [JSON]
  /// Every unmerged layer, which is what a rebase rewrites.
  let unmerged: [JSON]
  let selectedOpen: Bool

  init?(_ stack: JSON, layer: Int) {
    let layers = stack.items("layers")
    guard let number = stack["number"]?.int, let index = layers.firstIndex(where: { $0["number"]?.int == layer }) else { return nil }
    self.number = number
    self.layer = layer
    merging = layers.prefix(index + 1).filter { $0.text("state") != "merged" }
    unmerged = layers.filter { $0.text("state") != "merged" }
    selectedOpen = layers[index].text("state") == "open"
  }

  var canMerge: Bool {
    selectedOpen && !merging.isEmpty
      && merging.allSatisfy { !$0.text("headSha").isEmpty && $0.text("state") == "open" && !$0.has("isDraft") }
  }
  /// Some layer is closed or a draft, which is worth saying beside the disabled action.
  var blocked: Bool { merging.contains { $0.text("state") != "open" || $0.has("isDraft") } }
  var canRebase: Bool { !unmerged.isEmpty && unmerged.allSatisfy { !$0.text("headSha").isEmpty && $0.text("state") == "open" } }

  private func heads(_ layers: [JSON]) -> JSON {
    .array(layers.map { ["number": $0["number"] ?? .null, "headSha": $0["headSha"] ?? .null] })
  }

  /// A rebase is asked of the top layer; a merge of this one, pinned to the commit that was shown.
  func input(_ action: String, method: String?, head: JSON?) -> [String: JSON] {
    var input: [String: JSON] = ["action": JSON(action), "stackNumber": .number(Double(number)), "replyWithSummary": true]
    switch action {
    case "disable-auto-merge": break
    case "update-branch":
      input["number"] = unmerged.last?["number"]
      input["updateMethod"] = "rebase"
      input["expectedStackHeads"] = heads(unmerged)
    default:
      input["mergeMethod"] = JSON(method)
      input["expectedHeadSha"] = head
      input["expectedStackHeads"] = heads(merging)
    }
    return input
  }
}

/// A change that waits for a yes because it can't be taken back.
struct Pending: Identifiable {
  var id: String { title }
  let title: String
  let change: Change
  var note: String?
  /// Closing throws work away. Merging is what a pull request is for.
  var isLoss: Bool { if case .action("close", _) = change { true } else { false } }
}

/// Work handed to an agent.
enum Errand {
  case ask, explain, fix, conflicts
  case finding(Finding)
  case checkout(local: Bool)

  init?(_ name: String) {
    switch name {
    case "ask": self = .ask
    case "explain": self = .explain
    case "fix": self = .fix
    case "conflicts": self = .conflicts
    case "checkout": self = .checkout(local: false)
    default: return nil
    }
  }
}

extension Review {
  /// Set where the host can act on the whole stack this pull request is part of.
  var stackPlan: StackPlan? {
    permissions.actsOnStacks ? StackPlan(stack, layer: ref.number) : nil
  }

  /// Until the stack has been read, merging one layer of it alone must not be offered.
  var stackOwnsMerge: Bool {
    permissions.actsOnStacks && (stackUnread || stackPlan != nil)
  }

  /// Questions go to a new message; the rest get the branch checked out first, unless a thread is already open beside.
  func hand(_ errand: Errand, model: AppModel) {
    let beside: Bool = if case .thread = model.destination { true } else { false }
    let detail = data, activity = activity
    switch errand {
    case .ask, .explain:
      let handoff = if case .ask = errand { Handoff.ask(detail) } else { Handoff.explain(detail) }
      if !beside { model.destination = .newThread(Ref(server: ref.server, id: ref.project)) }
      handoff.write(into: model)
    case .fix:
      let handoff = Handoff.fix(detail, activity: activity, inThisThread: beside)
      if beside { handoff.write(into: model) } else { checkOut(local: false, then: handoff, model: model) }
    case .conflicts:
      let handoff = Handoff.conflicts(detail, inThisThread: beside)
      if beside { handoff.write(into: model) } else { checkOut(local: false, then: handoff, model: model) }
    case .finding(let finding):
      let handoff = Handoff.fix(finding, in: detail, inThisThread: beside)
      if beside { handoff.write(into: model) } else { checkOut(local: false, then: handoff, model: model) }
    case .checkout(let local):
      checkOut(local: local, then: nil, model: model)
    }
  }

  /// Puts a remark beside the message being written, with the pull request it belongs to, and
  /// nothing else: what to ask about it is the reader's to write.
  func addToChat(_ finding: Finding, model: AppModel) {
    guard let context = Handoff.remark(finding, detail: data, activity: activity) else { return }
    let reference = Handoff.context(data, instructions: [])
    if !model.contexts.contains(where: { $0.id == reference.id }) { model.attach(reference.draft) }
    model.attach(context.draft)
  }

  /// Selected lines and what was written about them, for the agent beside.
  func ask(about composing: Composing, model: AppModel) {
    Handoff.selection(composing.text, path: composing.draft.text("path"), range: composing.range, lines: composing.lines,
                      diff: composing.diff, detail: data).write(into: model)
    self.composing = nil
  }

  /// git.preparePullRequestThread, then a thread on what it checked out, linked to the pull request.
  private func checkOut(local: Bool, then handoff: Handoff?, model: AppModel) {
    guard !preparing else { return }
    guard let connection, let choice = server?.defaultModel(projectId: ref.project) else {
      refusal = "Choose a default model for this project first."
      return
    }
    preparing = true
    refusal = nil
    Task {
      defer { preparing = false }
      do {
        let id = UUID().uuidString.lowercased()
        let checkout = try await connection.call("git.preparePullRequestThread", ref.prepare(data, local: local, thread: id), limit: .seconds(120))
        let template = Command.launch(projectId: ref.project, text: "", model: choice, mode: server?.defaultMode(projectId: ref.project) ?? .askFirst, isPlanning: false, inNewWorktree: !local)
        guard let input = ref.launch(template.payload, checkout: checkout, title: data.text("title"), local: local, thread: id) else {
          throw ConnectionError.rejected(["message": "The checkout isn’t on the pull request’s latest commit. Check local changes before trying again."])
        }
        let result = try await connection.call(template.method, input, limit: .seconds(60))
        guard let thread = result["threadId"]?.string else { throw ConnectionError.unanswered }
        var unlinked: String?
        do { _ = try await connection.call("orchestration.dispatchCommand", ref.link(thread, url: data.text("url"))) }
        catch { unlinked = "Thread created, but linking failed. " + explain(error) }
        model.destination = .thread(Ref(server: ref.server, id: thread))
        handoff?.write(into: model)
        if let unlinked { model.problem = unlinked }
      } catch { refusal = explain(error) }
    }
  }
}

nonisolated extension Request {
  func prepare(_ data: JSON, local: Bool = false, thread: String? = nil) -> JSON {
    let input: JSON = ["cwd": JSON(data.text("workspaceRoot")), "reference": JSON(data.text("url")), "mode": local ? "local" : "worktree"]
    return input.adding(["threadId": JSON(thread)])
  }

  func launch(_ template: JSON, checkout: JSON, title: String, local: Bool = false, thread: String? = nil) -> JSON? {
    let branch = checkout.text("branch"), path = checkout.text("worktreePath")
    guard checkout["isOnPullRequestHead"]?.bool != false, !branch.isEmpty, local || !path.isEmpty else { return nil }
    let strategy: JSON = path.isEmpty ? ["type": "root", "branch": JSON(branch)]
      : ["type": "existing_worktree", "branch": JSON(branch), "worktreePath": JSON(path)]
    return template.adding([
      "workspaceStrategy": strategy, "title": JSON(String("\(label) \(title)".prefix(120))), "generateTitle": false,
      "initialMessage": .null, "threadId": JSON(thread),
    ])
  }
}

/// The button beside the review: whatever moves this pull request on.
struct PrimaryButton: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  @AppStorage("pullRequests.mergeMethod") private var lastMethod = "merge"

  var body: some View {
    let access = review.permissions
    let method = review.method(lastMethod)
    let blocked = review.data.has("unresolvedThreadsBlockMerge")
    let primary = access.primary(stacked: review.stackOwnsMerge)
    if primary == nil, let plan = review.stackPlan, plan.selectedOpen, access.can("merge") {
      Button("Merge Stack (\(plan.merging.count))…") {
        review.pending = Pending(title: "Merge Stack", change: .stack(plan, "merge", method: method), note: plan.note(method))
      }.disabled(!plan.canMerge || review.newer || review.saving)
    }
    switch primary {
    case .resolve:
      Button("Resolve Conflicts") { review.hand(.conflicts, model: model) }.disabled(review.preparing)
    case .ready:
      Button("Ready for Review") { review.perform(.action("ready")) }.disabled(review.saving)
    case .merge:
      Button(Permissions.mergeName(method) + "…") {
        review.pending = Pending(title: Permissions.mergeName(method), change: .action("merge", method))
      }.disabled(review.newer || review.saving || blocked).help(blocked ? Permissions.threadsBlockMerge : "")
    case .autoMerge:
      Button("Enable Auto-Merge…") {
        review.pending = Pending(title: "Enable Auto-Merge", change: .action("enable-auto-merge", method),
                                 note: "Merges with \(Permissions.mergeName(method).lowercased()) once the checks pass.")
      }.disabled(review.newer || review.saving)
    case .armed:
      Label(review.data["mergeQueue"] == nil ? "Auto-Merge On" : "Queued", systemImage: "clock.arrow.circlepath")
        .foregroundStyle(.secondary)
    case nil: EmptyView()
    }
  }
}

extension StackPlan {
  func note(_ method: String) -> String {
    "\(merging.map { "#\($0["number"]?.int ?? 0)" }.joined(separator: ", ")) · \(Permissions.mergeName(method))"
  }
}

/// Merging, arming and rebasing the stack as one.
struct StackActions: View {
  @Environment(Review.self) private var review
  let method: String

  var body: some View {
    if let plan = review.stackPlan {
      let access = review.permissions
      let armed = access.host.has("stackAutoMerge") && review.data["mergeQueue"] == nil && review.data.has("autoMergeEnabled")
      let count = plan.merging.count
      let stale = review.newer || review.saving
      if access.can("merge"), !armed, review.data["mergeQueue"] == nil {
        Button("Merge Stack (\(count))…") {
          review.pending = Pending(title: "Merge Stack", change: .stack(plan, "merge", method: method), note: plan.note(method))
        }.disabled(!plan.canMerge || stale)
      }
      if access.host.has("stackAutoMerge"), access.can("enable-auto-merge"), !armed, review.data["mergeQueue"] == nil {
        Button("Auto-Merge Stack (\(count))…") {
          review.pending = Pending(title: "Auto-Merge Stack", change: .stack(plan, "enable-auto-merge", method: method), note: plan.note(method))
        }.disabled(!plan.canMerge || stale)
      }
      if armed, access.can("disable-auto-merge") {
        Button("Cancel Stack Auto-Merge") { review.perform(.stack(plan, "disable-auto-merge", method: nil)) }.disabled(review.saving)
      }
      if access.viewer.has("stackRebase") {
        Button("Rebase Stack…") {
          review.pending = Pending(title: "Rebase Stack", change: .stack(plan, "update-branch", method: nil),
                                   note: "Rewrites the branches of \(plan.unmerged.count) pull requests.")
        }.disabled(!plan.canRebase || stale)
      }
    }
  }
}

/// The two places to check a pull request out to, and what to paste in a terminal instead.
struct CheckOutItems: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model

  var body: some View {
    Button("In a Separate Worktree") { review.hand(.checkout(local: false), model: model) }
    Button("In This Repository") { review.hand(.checkout(local: true), model: model) }
    Divider()
    if let command = CheckoutCommand.of(review.data, number: review.ref.number) {
      Button("Copy Checkout Command") { model.copy(command) }
    }
    Button("Copy Branch Name") { model.copy(review.data.text("headBranch")) }.disabled(review.data.text("headBranch").isEmpty)
  }
}

/// The actions menu, in the order of T3's.
struct ActionsMenu: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  @AppStorage("pullRequests.mergeMethod") private var lastMethod = "merge"
  private var data: JSON { review.data }
  private var access: Permissions { review.permissions }
  private var method: String { review.method(lastMethod) }

  var body: some View {
    Button("Ask a Question", systemImage: "questionmark.bubble") { review.hand(.ask, model: model) }
    Button("Explain This Pull Request", systemImage: "text.bubble") { review.hand(.explain, model: model) }
    let beside = if case .thread = model.destination { true } else { false }
    Button(beside ? "Fix Findings in This Thread" : "Fix Findings in a Thread", systemImage: "hammer") { review.hand(.fix, model: model) }
      .disabled(review.preparing || review.activity.isNull)
    Menu("Check Out") { CheckOutItems() }.disabled(review.preparing)
    if review.guidesEnabled && access.host.has("diff") {
      let running = review.guide["run"]?.text("_tag") == "Running"
      Button(running ? "Writing Guide…" : review.guide["guide"]?.object == nil ? "Write Guide" : "Rewrite Guide", systemImage: "map") {
        review.writeGuide()
      }.disabled(running || review.saving)
    }
    Divider()
    change
    Divider()
    state
    Divider()
    RequestLinks(ref: review.ref, data: data)
  }

  @ViewBuilder private var change: some View {
    if access.host["edit"]?.has("changeRequest") == true,
      access.viewer["editChangeRequest"]?.bool ?? (access.viewer.names("actions").contains("merge") ||
        (!data.text("viewer").isEmpty && data.text("viewer").lowercased() == data["author"]?.text("login").lowercased())) {
      Button("Edit Title and Description…") { review.editor = .edit }
    }
    if access.viewer.has("requestReviewers"), access.host["reviewers"]?.has("request") == true {
      Button("Request Reviewers…") { review.picking = .reviewers }
    }
    if access.allows("labels") { Button("Edit Labels…") { review.picking = .labels } }
    if access.editsMaintainerAccess {
      Toggle("Allow Edits from Maintainers", isOn: Binding(
        get: { data.has("maintainerCanModify") }, set: { review.perform(.maintainerEdits($0)) }))
        .help("Maintainers can push to this branch. If your fork has workflows, this can also give access to its secrets.")
        .disabled(review.saving)
    }
  }

  @ViewBuilder private var state: some View {
    if access.can("ready") { Button("Ready for Review") { review.perform(.action("ready")) } }
    if access.can("draft") { Button("Convert to Draft") { review.perform(.action("draft")) } }
    if access.can("approve-workflows") {
      confirmed("Approve Workflows to Run", .action("approve-workflows"), note: "Their code runs with this repository’s permissions.")
    }
    if access.can("update-branch") {
      Menu("Update Branch") {
        ForEach(access.updates, id: \.self) { update in
          confirmed("Update by \(update.capitalized)", .action("update-branch", update))
        }
      }.disabled(review.newer)
    }
    if review.stackPlan != nil { StackActions(method: method) }
    if access.can("merge") {
      if access.merges.count > 1 {
        Picker("Merge Method", selection: Binding(get: { method }, set: { (review.chosenMethod, lastMethod) = ($0, $0) })) {
          ForEach(access.merges, id: \.self) { Text(Permissions.mergeName($0)).tag($0) }
        }
      }
      if !review.stackOwnsMerge && !data.has("unresolvedThreadsBlockMerge") {
        confirmed("Merge Now", .action("merge", method), title: Permissions.mergeName(method)).disabled(review.newer)
      }
    }
    if access.can("disable-auto-merge"), review.stackPlan == nil {
      Button(data["mergeQueue"] == nil ? "Disable Auto-Merge" : "Remove from Queue") { review.perform(.action("disable-auto-merge")) }
    } else if access.can("enable-auto-merge"), !review.stackOwnsMerge {
      confirmed("Enable Auto-Merge", .action("enable-auto-merge", method)).disabled(review.newer)
    }
    if access.can("close") { confirmed("Close Pull Request", .action("close")) }
    if access.can("reopen") { Button("Reopen Pull Request") { review.perform(.action("reopen")) } }
    if access.can("revert") { confirmed("Revert Changes", .action("revert"), note: "Opens a pull request that undoes this one.") }
    if access.can("delete-branch") {
      let repository = data["headRepositoryNameWithOwner"]?.string ?? review.ref.repository
      confirmed("Delete Branch", .action("delete-branch"),
                note: "Deletes \(data.text("headBranch")) from \(repository). Local branches and worktrees are not changed.")
    }
  }

  private func confirmed(_ name: String, _ change: Change, title: String? = nil, note: String? = nil) -> some View {
    Button(name + "…") { review.pending = Pending(title: title ?? name, change: change, note: note) }
  }
}
