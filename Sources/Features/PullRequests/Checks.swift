import O2Core
import SwiftUI
import T3Kit

/// Rules for a pull request's checks.
nonisolated enum Checks {
  /// T3 reads again after this long while a check has not finished (pullRequestChecks.ts).
  static let wait = Duration.seconds(45)

  static func running(_ detail: JSON) -> Bool {
    detail.text("state") == "open" && detail.items("checks").contains { ["pending", "action-required"].contains($0.text("status")) }
  }

  /// What the host says about the checks now, laid into the pull request read earlier
  /// (resolvePullRequestDetailChecks). `newer` decides where neither says when it was read.
  static func resolve(_ detail: JSON, with found: JSON, newer: Bool) -> JSON {
    guard !detail.isNull, found["checks"] != nil else { return detail }
    let later = if let read = found["observedAt"]?.number, let held = detail["observedAt"]?.number { read >= held } else { newer }
    guard later else { return detail }
    var approvals = found["workflowApprovalsRequired"]
    if approvals == nil {
      let waiting = found.items("checks").contains { $0.text("status") == "action-required" }
      approvals = detail["workflowApprovalsRequired"] != nil && !waiting ? 0 : detail["workflowApprovalsRequired"]
    }
    return detail.adding([
      // A cached answer about the checks must not reopen what is known to be merged.
      "state": detail.text("state") == "merged" ? "merged" : found["state"] ?? detail["state"] ?? .null,
      "checks": found["checks"] ?? [], "workflowApprovalsRequired": approvals ?? .null,
    ])
  }

  /// Those that need someone, those still running, and the rest (groupPullRequestChecks).
  static func groups(_ checks: [JSON]) -> (attention: [JSON], running: [JSON], done: [JSON]) {
    func having(_ states: String...) -> [JSON] { checks.filter { states.contains($0.text("status")) } }
    return (having("failure", "cancelled", "action-required"), having("pending"), having("success", "skipped", "neutral"))
  }

  static func title(_ state: String) -> String {
    switch state {
    case "failing": "Some Checks Were Not Successful"
    case "pending": "Some Checks Haven’t Completed Yet"
    default: "All Checks Have Passed"
    }
  }
}

/// The header's checks mark, opened: what needs someone first, what passed out of the way.
struct ChecksList: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  let close: () -> Void
  @State private var showsAll = false

  var body: some View {
    let checks = review.data.items("checks")
    let groups = Checks.groups(checks)
    let collapses = !(groups.attention + groups.running).isEmpty && !groups.done.isEmpty
    let shown = groups.attention + groups.running + (showsAll || !collapses ? groups.done : [])
    VStack(alignment: .leading, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(Checks.title(review.permissions.checksState ?? "")).font(.headline)
        Text(Activity.describe(checks: checks)).font(.callout).foregroundStyle(.secondary)
      }
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 7) {
          ForEach(Array(shown.enumerated()), id: \.offset) { _, check in row(check) }
        }
      }.frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
      if collapses {
        Button(showsAll ? "Show Less" : "Show All \(checks.count)") { withAnimation(Motion.fold) { showsAll.toggle() } }.buttonStyle(.link)
      }
    }.padding(14).frame(width: 380, alignment: .leading)
  }

  private func row(_ check: JSON) -> some View {
    HStack(spacing: 8) {
      StatusMark(state: check.text("status"))
      Text(check.text("name")).lineLimit(1).truncationMode(.middle)
        .help(check["description"]?.string ?? check.text("name"))
      Spacer(minLength: 8)
      Text(Activity.status(check: check)).foregroundStyle(.secondary).fixedSize()
      if Finding.fails(check) {
        FixButton { close(); review.hand(.finding(.check(check)), model: model) }.labelStyle(.iconOnly)
      }
      if let url = check.webURL { Link("Logs", destination: url).fixedSize() }
    }.accessibilityElement(children: .contain)
  }
}

/// Hands one finding to an agent: here beside a thread, else in a new one.
struct FixButton: View {
  @Environment(Review.self) private var review
  @Environment(AppModel.self) private var model
  let run: () -> Void

  var body: some View {
    let beside = if case .thread = model.destination { true } else { false }
    Button("Fix", systemImage: "hammer", action: run).buttonStyle(.borderless).disabled(review.preparing)
      .help(beside ? "Fix in This Thread" : "Fix in a New Thread")
  }
}
