import O2Core
import SwiftUI
import T3Kit

/// Workflows, their runs and scheduled tasks.
struct WorkflowsPage: View {
  @Environment(AppModel.self) private var model
  @Bindable private var state = PageState.shared

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      content.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .task(id: Automations.followKey(model)) { Automations.shared.follow(model) }
    .sheet(item: $state.sheet) { sheet in
      Group {
        switch sheet {
        case .start(let start): StartSheet(start: start)
        case .editor(let editor): TaskEditor(editor: editor)
        case .deliveries(let deliveries): DeliveriesSheet(deliveries: deliveries)
        }
      }
      .environment(model)
    }
    .confirmationDialog(
      "Delete “\(state.deleting?.task.title ?? "")”?", isPresented: Binding(get: { state.deleting != nil }, set: { if !$0 { state.deleting = nil } }),
      titleVisibility: .visible, presenting: state.deleting
    ) { asked in
      Button("Delete", role: .destructive) {
        guard let server = model.server(asked.server) else { return }
        Task { await Automations.shared.delete(asked.task, on: server, model: model) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { _ in
      Text("This cannot be undone.")
    }
    .confirmationDialog(
      "Stop \(state.stopping?.run.title ?? "")?", isPresented: Binding(get: { state.stopping != nil }, set: { if !$0 { state.stopping = nil } }),
      titleVisibility: .visible, presenting: state.stopping
    ) { asked in
      Button("Stop Run", role: .destructive) {
        guard let server = model.server(asked.server) else { return }
        Task { await Automations.shared.cancel(asked.run.id, on: server, model: model) }
      }
      Button("Keep Running", role: .cancel) {}
    } message: { _ in
      Text("Its agents stop and the run cannot be resumed.")
    }
  }

  // MARK: Header

  private var header: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        sections
        Spacer(minLength: 12)
        controls
      }
      VStack(alignment: .leading, spacing: 8) {
        sections
        HStack(spacing: 12) {
          Spacer(minLength: 0)
          controls
        }
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 10)
  }

  private var sections: some View {
    Picker("Show", selection: $state.section) {
      ForEach(PageState.Section.allCases, id: \.self) { Text($0.title).tag($0) }
    }
    .pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityLabel("Show")
  }

  @ViewBuilder private var controls: some View {
    if model.servers.count > 1 { serverPicker }
    if let server = state.server(model) {
      let feed = Automations.shared.feed(server.id)
      if state.section == .schedules {
        Button("New Task", systemImage: "plus") { state.edit(nil, on: server, model: model) }
          .disabled(server.status != .online || feed.schedules != .ready)
          .fixedSize()
      } else if state.section != .definitions {
        Menu("Start…", systemImage: "play") {
          ForEach(feed.snapshot.workflows) { workflow in
            Button(workflow.name) { state.sheet = .start(StartModel(server: server, workflow: workflow.name)) }
          }
        }
        .disabled(feed.workflows != .ready || feed.snapshot.workflows.isEmpty)
        .help("Start a workflow")
        .fixedSize()
      }
    }
  }

  private var serverPicker: some View {
    Picker(
      "Machine",
      selection: Binding(
        get: { state.section == .schedules && state.allServers ? "" : state.server(model)?.id ?? "" },
        set: { id in
          if state.section == .schedules { state.allServers = id.isEmpty }
          if !id.isEmpty, id != state.serverId { (state.serverId, state.runId, state.workflow, state.tab) = (id, nil, nil, nil) }
        })
    ) {
      if state.section == .schedules { Text("All Machines").tag("") }
      ForEach(model.servers) { server in
        Text(server.status == .online ? server.name : "\(server.name) (offline)").tag(server.id)
      }
    }
    .fixedSize()
  }

  // MARK: Content

  @ViewBuilder private var content: some View {
    if model.servers.isEmpty {
      ContentUnavailableView("No Machines", systemImage: "desktopcomputer", description: Text("Connect a machine to see its workflows and scheduled tasks."))
    } else if state.section == .schedules {
      TasksView()
    } else if let server = state.server(model) {
      let feed = Automations.shared.feed(server.id)
      switch feed.workflows {
      case .ready:
        VStack(spacing: 0) {
          Notices(server: server, feed: feed)
          switch state.section {
          case .workflows: WorkflowList(server: server, feed: feed)
          case .definitions: DefinitionsView(server: server, feed: feed).id(server.id)
          default: RunsView(server: server, feed: feed)
          }
        }
      case .loading:
        if server.status == .online {
          ProgressView("Loading workflow runs…")
        } else {
          ContentUnavailableView(
            "\(server.name) Is Not Connected", systemImage: "wifi.slash", description: Text("Its workflows show when it reconnects."))
        }
      case .off:
        ContentUnavailableView {
          Label("Workflows Are Off", systemImage: Page.workflows.symbol)
        } description: {
          Text("Turn them on for \(server.name) here, or in T3 Code under Settings → Labs.")
        } actions: {
          Button("Turn On Workflows") { Task { await Automations.shared.turnOnWorkflows(on: server, model: model) } }
            .disabled(server.status != .online)
        }
      case .unsupported:
        ContentUnavailableView(
          "Workflows Need a Newer T3 Code", systemImage: "arrow.down.circle",
          description: Text("Update T3 Code on \(server.name) to see and run workflows."))
      case .failed(let message):
        ContentUnavailableView {
          Label("Could Not Load Workflow Runs", systemImage: "exclamationmark.triangle")
        } description: {
          Text(message)
        } actions: {
          Button("Try Again") { feed.retry(server) }
        }
      }
    }
  }
}

/// What a person should know before trusting the list: the server is away, or a workflow file on it
/// does not load.
private struct Notices: View {
  let server: Server
  let feed: Feed

  var body: some View {
    if server.status != .online {
      Notice(symbol: "wifi.slash", text: "Not connected to \(server.name). Showing what was last known.")
    }
    if let problem = feed.snapshot.problem {
      Notice(symbol: "exclamationmark.triangle", text: "A workflow file has a problem. The last version that did keeps running. \(problem)")
    }
  }
}

struct Notice: View {
  let symbol: String
  let text: String

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: symbol).foregroundStyle(.orange)
      // Not fixedSize: outside a scroll view that makes the window measure it at no width, far too tall.
      Text(text).font(.callout).textSelection(.enabled).lineLimit(4).help(text)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16).padding(.vertical, 8)
    Divider()
  }
}

/// Every workflow there is, so one learns what exists as well as what ran.
private struct WorkflowList: View {
  @Environment(AppModel.self) private var model
  let server: Server
  let feed: Feed

  var body: some View {
    let groups = RunGroups(workflows: feed.snapshot.workflows, runs: feed.snapshot.runs, questions: feed.snapshot.questions)
    if groups.sections.isEmpty {
      NoRuns()
    } else {
      List(groups.sections, id: \.name) { section in
        let workflow = feed.snapshot.workflows.first { $0.name == section.name }
        let count = feed.snapshot.runs.count { $0.workflow == section.name }
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          VStack(alignment: .leading, spacing: 2) {
            Text(section.name).fontWeight(.medium)
            Text(line(workflow, neverRan: section.neverRan, count: count, active: section.active.count))
              .font(.callout).foregroundStyle(.secondary)
          }
          .accessibilityElement(children: .combine)
          Spacer(minLength: 8)
          Button("Show Runs") {
            (PageState.shared.section, PageState.shared.workflow, PageState.shared.tab, PageState.shared.runId, PageState.shared.filter) =
              (.runs, section.name, .all, nil, "")
          }
          .disabled(section.neverRan)
          Button("Start…") { PageState.shared.sheet = .start(StartModel(server: server, workflow: section.name)) }
            .disabled(workflow == nil)
        }
        .padding(.vertical, 4)
      }
      .listStyle(.inset)
    }
  }

  private func line(_ workflow: WorkflowSummary?, neverRan: Bool, count: Int, active: Int) -> String {
    var parts: [String] = []
    if let workflow {
      parts.append("Version \(workflow.version)")
      parts += workflow.triggers
    } else {
      parts.append("No longer registered")
    }
    if neverRan { parts.append("Has not run yet") } else { parts.append(count == 1 ? "1 run" : "\(count) runs") }
    if active > 0 { parts.append("\(active) under way") }
    return parts.joined(separator: " · ")
  }
}

struct NoRuns: View {
  var body: some View {
    ContentUnavailableView(
      "No Workflow Runs Yet", systemImage: Page.workflows.symbol,
      description: Text(
        "A workflow ties agents, code, schedules and questions to you into one run that survives restarts. Write one under Definitions, or ask an agent to."
      ))
  }
}
