import T3Kit

/// What the details card can show, by T3's names and with T3's defaults (threadDetailsItems.ts).
package enum CardItem: String, CaseIterable, Identifiable {
  case environment, workspace, openIn, scripts, branch, gitActions, repositories, changes, servers, automations, lineage, sideChats, tasks, usage

  package var id: Self { self }

  package var title: String {
    switch self {
    case .environment: "Machine"
    case .workspace: "Local Checkout or Worktree"
    case .openIn: "Open in Editor"
    case .scripts: "Project Scripts"
    case .branch: "Branch and Pull Requests"
    case .gitActions: "Git Actions"
    case .repositories: "Repositories"
    case .changes: "Changes"
    case .servers: "Servers"
    case .automations: "Automations"
    case .lineage: "Lineage"
    case .sideChats: "Side Chats"
    case .tasks: "Tasks"
    case .usage: "Usage Limits"
    }
  }
}

extension Choices {
  private static let items = "threadDetailsItems"
  private var chosen: [String: JSON] { self[Self.items]?.object ?? [:] }

  package func shows(_ item: CardItem) -> Bool {
    chosen[item.rawValue]?.bool ?? startsShown(item)
  }

  /// Rows that T3 split out of another one start as that one was set.
  private func startsShown(_ item: CardItem) -> Bool {
    switch item {
    case .gitActions: false
    case .usage: self["threadDetailsUsageEnabled"]?.bool ?? false
    case .repositories: chosen[CardItem.gitActions.rawValue]?.bool ?? true
    case .workspace: chosen[CardItem.environment.rawValue]?.bool ?? true
    default: true
    }
  }

  package func show(_ item: CardItem, _ isShown: Bool) {
    var items = chosen
    // Changing the older row must not take the one split out of it along.
    let split: CardItem? = item == .gitActions ? .repositories : item == .environment ? .workspace : nil
    if let split, items[split.rawValue] == nil { items[split.rawValue] = .bool(shows(split)) }
    items[item.rawValue] = .bool(isShown)
    self[Self.items] = .object(items)
  }

  package var hasDefaultCard: Bool { CardItem.allCases.allSatisfy { shows($0) == ($0 != .gitActions && $0 != .usage) } }
  package func resetCard() {
    self[Self.items] = [:]
    self["threadDetailsUsageEnabled"] = false
  }
}
