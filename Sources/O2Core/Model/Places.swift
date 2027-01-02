import Foundation

/// What the main area shows.
package enum Destination: Hashable {
  case thread(Ref)
  /// Each new thread has a draft of its own, so several can wait in the list.
  case newThread(Ref?, draft: String = UUID().uuidString)
  case settings
  case page(Page)

  /// Settings and pages, which a person visits and then leaves for the thread again.
  package var isPage: Bool {
    switch self {
    case .settings, .page: true
    case .thread, .newThread: false
    }
  }
}

/// Parts of T3 Code that fill the main area.
package enum Page: String, CaseIterable, Identifiable {
  case pullRequests, issues, usage, workflows

  package var id: String { rawValue }

  package var title: String {
    switch self {
    case .pullRequests: "Pull Requests"
    case .issues: "Issues"
    case .usage: "Usage"
    case .workflows: "Workflows"
    }
  }

  package var symbol: String {
    switch self {
    case .pullRequests: "arrow.triangle.pull"
    case .issues: "smallcircle.filled.circle"
    case .usage: "chart.bar.xaxis"
    case .workflows: "point.3.connected.trianglepath.dotted"
    }
  }
}

/// A tab in the panel on the right.
package struct Panel: Hashable, Identifiable, Codable {
  package enum Kind: String, CaseIterable, Codable {
    case changes, files, file, terminal, browser, pullRequest, issue, subagents, thread

    /// Several files or pull requests can be open, but only one list of changes.
    package var isSingle: Bool { [.changes, .files, .browser, .subagents].contains(self) }

    package var title: String {
      switch self {
      case .changes: "Changes"
      case .files: "Files"
      case .file: "File"
      case .terminal: "Terminal"
      case .browser: "Browser"
      case .pullRequest: "Pull Request"
      case .issue: "Issue"
      case .subagents: "Subagents"
      case .thread: "Thread"
      }
    }

    package var symbol: String {
      switch self {
      case .changes: "plus.forwardslash.minus"
      case .files: "folder"
      case .file: "doc.text"
      case .terminal: "terminal"
      case .browser: "globe"
      case .pullRequest: "arrow.triangle.pull"
      case .issue: "smallcircle.filled.circle"
      case .subagents: "person.2"
      case .thread: "bubble.left.and.bubble.right"
      }
    }
  }

  package var kind: Kind
  /// Which one, in the words of the feature that shows it: a path, a number, a source of changes.
  package var value: String
  package var title: String

  package init(_ kind: Kind, _ value: String = "", title: String? = nil) {
    self.kind = kind
    self.value = value
    self.title = title ?? kind.title
  }

  package var id: String { kind.isSingle ? kind.rawValue : "\(kind.rawValue) \(value)" }

  /// Another conversation beside this one: a subagent or a side chat on the same server.
  package static func thread(_ id: String, title: String? = nil) -> Panel { Panel(.thread, id, title: title) }

  /// All changes on the branch.
  package static let branchChanges = Panel(.changes)
  /// What one turn changed.
  package static func changes(threadId: String, turn: Int) -> Panel { Panel(.changes, "\(threadId) \(turn)") }
}

/// The tabs open beside one thread or page.
package struct PanelSet: Hashable {
  package var open: [Panel] = []
  package var selectedId: Panel.ID?
  package var isShown = false
  /// It covers the thread. Not kept between launches.
  package var isMaximized = false
  package var selected: Panel? { open.first { $0.id == selectedId } }

  private struct Saved: Codable {
    let server: String
    let thread: String
    let open: [Panel]
    let selected: Panel.ID?
    var isShown: Bool?
  }

  /// The tabs of threads, to have them back at the next launch.
  package static func data(_ sets: [Destination: PanelSet]) -> Data {
    let saved = sets.compactMap { place, set -> Saved? in
      guard case .thread(let ref) = place, set != PanelSet() else { return nil }
      return Saved(server: ref.server, thread: ref.id, open: set.open, selected: set.selectedId, isShown: set.isShown)
    }
    return (try? JSONEncoder().encode(saved)) ?? Data()
  }

  package static func read(_ data: Data) -> [Destination: PanelSet] {
    let saved = (try? JSONDecoder().decode([Saved].self, from: data)) ?? []
    return Dictionary(saved.map { (.thread(Ref(server: $0.server, id: $0.thread)), PanelSet(open: $0.open, selectedId: $0.selected, isShown: $0.isShown ?? false)) }) { $1 }
  }
}
