import O2Core
import SwiftUI
import T3Kit

/// The workflow runs about this, or that touched it, on any machine (WorkflowRunsAbout).
struct RunsAbout: View {
  @Environment(AppModel.self) private var model
  /// What T3 is asked by: the web address and the reference.
  let input: JSON
  @State private var rows = [Row]()

  struct Row: Identifiable, Equatable {
    var id: String { "\(environment) \(run)" }
    let environment: String
    let run: String
    let workflow: String
    let title: String
    let state: String
    let question: String
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if !rows.isEmpty {
        Text("Workflow Runs").font(.headline)
        ForEach(rows) { row in
          Button { open(row) } label: {
            HStack(spacing: 6) {
              Text(row.workflow).foregroundStyle(.secondary)
              Text(row.title).lineLimit(1)
              if !row.question.isEmpty { Text(row.question).foregroundStyle(.secondary).lineLimit(1) }
              Spacer(minLength: 8)
              Text(row.state).foregroundStyle(.secondary).fixedSize()
            }.contentShape(.rect)
          }.buttonStyle(.plain).accessibilityHint("Opens the run")
        }
      }
    }
    .task(id: input) { await load() }
  }

  private func open(_ row: Row) {
    var link = URLComponents()
    link.path = "/workflows"
    link.queryItems = [URLQueryItem(name: "env", value: row.environment), URLQueryItem(name: "run", value: row.run)]
    if let url = link.url { model.open(link: url) }
  }

  private func load() async {
    var found = [Row]()
    for server in model.servers {
      guard let connection = server.connection, let environment = server.environmentId,
        // A machine without workflows refuses, which is no news to anyone.
        let about = try? await connection.call("workflows.about", input, limit: .seconds(20)) else { continue }
      found += Self.rows(about, environment: environment)
      if Task.isCancelled { return }
    }
    rows = found
  }

  nonisolated static func rows(_ about: JSON, environment: String) -> [Row] {
    let questions = (about["questions"]?.array ?? [])
    return (about["runs"]?.array ?? []).compactMap { run in
      let id = run["runId"]?.string ?? ""
      guard !id.isEmpty else { return nil }
      let asked = questions.first { $0["runId"]?.string == id }
      let title = asked?["request"]?["title"]?.string ?? asked?["name"]?.string ?? ""
      let state = asked != nil ? "Needs you" : word(run["status"]?.string ?? "", detail: run["detail"]?.string ?? "")
      return Row(environment: environment, run: id, workflow: run["workflow"]?.string ?? "",
                 title: run["title"]?.string ?? run["workflow"]?.string ?? "", state: state, question: title)
    }
  }

  nonisolated static func word(_ status: String, detail: String) -> String {
    switch status {
    case "running": "Working"
    case "waiting":
      detail.hasPrefix("agent ") ? "Working" : detail.hasPrefix("sleep ") ? "Sleeping" : detail.hasPrefix("queue ") ? "Queued" : "Waiting"
    case "completed": "Done"
    default: status.isEmpty ? "Unknown" : status.capitalized
    }
  }
}
