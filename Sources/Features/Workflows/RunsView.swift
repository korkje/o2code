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

  @FocusState private var filterFocused: Bool
  @FocusState private var listFocused: Bool

  private typealias Listing = PageState.Listing

  var body: some View {
    let listing = state.listing(feed, server: server.id)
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
    .onChange(of: state.runId) { state.armed = nil }
    .onChange(of: state.filterAsks) { filterFocused = true }
    // The queue is worked with the keyboard, so it has it once it shows.
    .onChange(of: listing.tab, initial: true) { if listing.tab == .needsYou, !AppModel.isStudio { listFocused = true } }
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
          SearchField("Filter Runs", text: $state.filter, focus: $filterFocused)
          if feed.snapshot.workflows.count > 1 || listing.tab == .needsYou { filterMenu(listing) }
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
          RunRow(node: node, answered: listing.tab == .needsYou ? state.answered[node.id]?.choice : nil).tag(node.id)
        }
        .listStyle(.inset)
        .focused($listFocused)
        .onKeyPress(phases: .down) { press in
          guard press.modifiers.isEmpty else { return .ignored }
          let key = press.key == .return ? "\r" : press.key == .escape ? "\u{1B}" : press.characters
          return state.press(key, feed: feed, server: server.id) ? .handled : .ignored
        }
      }
      footer(listing)
    }
  }

  private func filterMenu(_ listing: Listing) -> some View {
    let isFiltered = state.workflow != nil || (listing.tab == .needsYou && (state.kind != nil || state.newestFirst))
    return Menu("Filter and Sort", systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
      if listing.tab == .needsYou {
        Picker("Sort", selection: $state.newestFirst) {
          Text("Oldest First").tag(false)
          Text("Newest First").tag(true)
        }
        .pickerStyle(.inline)
        if listing.kinds.count > 1 || state.kind != nil {
          Picker("Kind", selection: $state.kind) {
            Text("All Kinds").tag(String?.none)
            ForEach(listing.kinds, id: \.kind) { Text("\($0.label) (\($0.count))").tag(String?.some($0.kind)) }
          }
          .pickerStyle(.inline)
        }
      }
      if feed.snapshot.workflows.count > 1 {
        Picker("Workflow", selection: $state.workflow) {
          Text("All Workflows").tag(String?.none)
          ForEach(feed.snapshot.workflows) { Text($0.name).tag(String?.some($0.name)) }
        }
        .pickerStyle(.inline)
      }
    }
    .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().help("Filter and sort")
  }

  private func empty(_ listing: Listing) -> String {
    if listing.tab == .needsYou, listing.hidden > 0 {
      return listing.hidden == 1 ? "1 more waits outside this filter." : "\(listing.hidden) more wait outside this filter."
    }
    if !state.filter.isEmpty { return "No run matches the filter." }
    if let workflow = state.workflow, !feed.snapshot.runs.contains(where: { $0.workflow == workflow }) { return "Has not run yet." }
    return switch listing.tab {
    case .needsYou: "Nothing here waits on you."
    case .running: "Nothing is running."
    case .all: "No run matches the filter."
    }
  }

  @ViewBuilder private func footer(_ listing: Listing) -> some View {
    let older = feed.snapshot.unlistedRuns
    let done = listing.tab == .needsYou ? listing.rows.filter { state.answered[$0.id] != nil }.count : 0
    if done > 0 {
      Divider()
      Text(listing.needsYou == 0 ? "Queue clear. \(done) answered in this session." : "\(done) answered")
        .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 6)
    }
    if listing.tab == .needsYou, listing.needsYou > 0 {
      Divider()
      Text("J K move · 1–9 choose · ↩ send · R reason · / filter")
        .font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 10).padding(.vertical, 5)
    }
    if listing.tab == .needsYou, listing.hidden > 0, !listing.rows.isEmpty {
      Button("Show All") { (state.filter, state.kind, state.workflow) = ("", nil, nil) }
        .buttonStyle(.link).font(.callout).padding(.bottom, 5)
    }
    if listing.tab != .needsYou, listing.skipped > 0 || older > 0 {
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
  var answered: String?

  var body: some View {
    let state = RunState(node)
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: answered == nil ? state.symbol : "checkmark.circle.fill")
        .foregroundStyle(answered == nil ? state.tone.style : AnyShapeStyle(.secondary)).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline) {
          Text(node.run.title).fontWeight(.medium).lineLimit(1).strikethrough(answered != nil)
          Spacer(minLength: 6)
          Text(Wording.ago(node.run.updatedAt)).font(.caption).foregroundStyle(.secondary).fixedSize()
        }
        Text(answered.map { "Answered: \($0)" } ?? node.now).font(.callout).foregroundStyle(.secondary).lineLimit(2)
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
