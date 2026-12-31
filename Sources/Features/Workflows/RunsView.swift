import O2Core
import SwiftUI
import T3Kit

/// The runs on the left and the picked one beside them, or one at a time where it is narrow.
struct RunsView: View {
  @Environment(AppModel.self) private var model
  @Bindable private var state = PageState.shared
  let server: Server
  let feed: Feed
  @State private var isNarrow = false

  private struct Listing {
    var all: [RunNode]
    var rows: [RunNode]
    var tab: RunTab
    var needsYou: Int
    var skipped: Int
  }

  private var listing: Listing {
    let snapshot = feed.snapshot
    let (runs, skipped) = RunGroups.listed(snapshot.runs, showSkipped: state.showSkipped)
    let groups = RunGroups(workflows: snapshot.workflows, runs: runs, questions: snapshot.questions)
    let tab = state.tab ?? groups.defaultTab
    var rows = groups.list(tab)
    if let workflow = state.workflow { rows = rows.filter { $0.involves(workflow) } }
    rows = rows.filter { RunGroups.matches($0, state.filter) }
    return Listing(all: groups.everyNode, rows: rows, tab: tab, needsYou: groups.needsYou.count, skipped: skipped)
  }

  var body: some View {
    let listing = listing
    Group {
      if feed.snapshot.runs.isEmpty, state.runId == nil {
        NoRuns()
      } else if isNarrow {
        if let id = state.runId {
          detail(id, listing, back: { state.runId = nil })
        } else {
          list(listing, selected: nil)
        }
      } else {
        // As in T3, a run is open beside the list without picking one.
        let id = state.runId ?? listing.rows.first?.id
        HStack(spacing: 0) {
          list(listing, selected: id).frame(width: 300)
          Divider()
          Group {
            if let id {
              detail(id, listing, back: nil)
            } else {
              ContentUnavailableView("No Run Selected", systemImage: Page.workflows.symbol)
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onGeometryChange(for: Bool.self) { $0.size.width < 700 } action: { isNarrow = $0 }
  }

  private func detail(_ id: String, _ listing: Listing, back: (() -> Void)?) -> some View {
    let node = listing.all.first { $0.id == id }
    let parent = node?.run.parentRunId.flatMap { parent in feed.snapshot.runs.first { $0.id == parent } }
    return RunView(server: server, feed: feed, runId: id, node: node, parent: parent, back: back).id("\(server.id) \(id)")
  }

  private func list(_ listing: Listing, selected: String?) -> some View {
    VStack(spacing: 0) {
      VStack(spacing: 6) {
        Picker("Runs", selection: Binding(get: { listing.tab }, set: { state.tab = $0 })) {
          ForEach(RunTab.allCases, id: \.self) { tab in
            Text(tab == .needsYou && listing.needsYou > 0 ? "\(tab.title) \(listing.needsYou)" : tab.title).tag(tab)
          }
        }
        .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Which runs")
        HStack(spacing: 6) {
          TextField("Filter", text: $state.filter).textFieldStyle(.roundedBorder).accessibilityLabel("Filter runs")
          if feed.snapshot.workflows.count > 1 {
            Menu(state.workflow ?? "All Workflows", systemImage: "line.3.horizontal.decrease") {
              Toggle("All Workflows", isOn: Binding(get: { state.workflow == nil }, set: { _ in state.workflow = nil }))
              Divider()
              ForEach(feed.snapshot.workflows) { workflow in
                Toggle(workflow.name, isOn: Binding(get: { state.workflow == workflow.name }, set: { _ in state.workflow = workflow.name }))
              }
            }
            .labelStyle(.iconOnly).fixedSize().help(state.workflow.map { "Workflow: \($0)" } ?? "All workflows")
          }
        }
        if let workflow = state.workflow {
          HStack {
            Text("Only \(workflow)").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Show All") { state.workflow = nil }.buttonStyle(.link).font(.caption)
          }
        }
      }
      .padding(8)
      Divider()
      if listing.rows.isEmpty {
        Text(empty(listing)).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(20)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(listing.rows, selection: Binding(get: { selected }, set: { if let id = $0 { state.runId = id } })) { node in
          RunRow(node: node).tag(node.id)
        }
        .listStyle(.inset)
      }
      footer(listing)
    }
  }

  private func empty(_ listing: Listing) -> String {
    if !state.filter.isEmpty { return "No run matches the filter." }
    if let workflow = state.workflow, !feed.snapshot.runs.contains(where: { $0.workflow == workflow }) { return "Has not run yet." }
    return switch listing.tab {
    case .needsYou: "Nothing waits on you."
    case .running: "Nothing is running."
    case .all: "No run matches the filter."
    }
  }

  @ViewBuilder private func footer(_ listing: Listing) -> some View {
    let older = feed.snapshot.unlistedRuns
    if listing.skipped > 0 || older > 0 {
      Divider()
      HStack {
        if listing.skipped > 0 {
          Button(state.showSkipped ? "Hide Skipped" : "Show \(listing.skipped) Skipped") { state.showSkipped.toggle() }.buttonStyle(.link)
        }
        Spacer()
        if older > 0 { Text(older == 1 ? "1 older run not listed" : "\(older) older runs not listed").foregroundStyle(.secondary) }
      }
      .font(.callout).padding(.horizontal, 10).padding(.vertical, 6)
    }
  }
}

struct StateLabel: View {
  let state: RunState

  var body: some View {
    Text(state.word).foregroundStyle(state.tone.style)
  }
}

extension RunState.Tone {
  var style: AnyShapeStyle {
    switch self {
    case .input: AnyShapeStyle(.orange)
    case .failed: AnyShapeStyle(.red)
    case .working: AnyShapeStyle(.blue)
    case .quiet, .done: AnyShapeStyle(.secondary)
    }
  }

}

extension RunState {
  var symbol: String {
    switch tone {
    case .input: "questionmark.circle.fill"
    case .failed: "exclamationmark.circle.fill"
    case .working: "circle.dotted.circle"
    case .done: "checkmark.circle"
    // Quiet covers both runs that will go on by themselves and runs that are over.
    case .quiet:
      switch word {
      case "Sleeping": "moon.circle"
      case "Queued", "Waiting": "hourglass.circle"
      default: "stop.circle"
      }
    }
  }
}

private struct RunRow: View {
  let node: RunNode

  var body: some View {
    let state = RunState(node)
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: state.symbol).foregroundStyle(state.tone.style).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline) {
          Text(node.run.title).fontWeight(.medium).lineLimit(1)
          Spacer(minLength: 6)
          Text(Wording.ago(node.run.updatedAt)).font(.caption).foregroundStyle(.secondary).fixedSize()
        }
        Text(node.now).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        HStack(spacing: 4) {
          StateLabel(state: state)
          Text("· \(node.run.workflow)").foregroundStyle(.secondary)
        }
        .font(.caption).lineLimit(1)
      }
    }
    .padding(.vertical, 3)
    .accessibilityElement(children: .combine)
  }
}
