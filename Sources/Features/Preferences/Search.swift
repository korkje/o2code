import Foundation
import O2Core
import SwiftUI

/// One thing the search can find.
struct Entry: Identifiable {
  /// The setting's path, which its row also has, so a result can bring it into view.
  let id: String
  let title: String
  let pane: String
  let section: String
  var terms = ""
}

/// T3's search over every setting (settingsSearch.ts).
enum Search {
  static func results(_ query: String, in entries: [Entry]) -> [Entry] {
    let normal = { (text: String) in
      text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    let query = normal(query)
    guard !query.isEmpty else { return [] }
    let words = query.split(separator: " ")
    return entries.enumerated().compactMap { index, entry -> (Int, Int, Entry)? in
      let title = normal(entry.title)
      let fields = [title, normal(entry.section), normal(entry.terms)]
      guard words.allSatisfy({ word in fields.contains { $0.contains(word) } }) else { return nil }
      let rank =
        title == query ? 5 : title.hasPrefix(query) ? 4 : title.contains(query) ? 3 : words.allSatisfy { title.contains($0) } ? 2
        : fields.contains { $0.contains(query) } ? 1 : 0
      return (rank, index, entry)
    }
    .sorted { ($1.0, $0.1) < ($0.0, $1.1) }.map(\.2)
  }

  /// The settings that share a section of a long form. Rows far down don't exist until their section
  /// is near, so a jump goes to the section first.
  static let sections: [String: [String]] = [
    "agents": ["continueThreadsAfterServerUpdate", "keepAwakeWhileAgentsWork", "backgroundActivity"],
    "privacy": ["telemetryTier", "agentFeedback.mode"],
    "snooze": ["snoozePresets", "snoozeLimitedThreads", "autoResumeLimitedThreads"],
    "settle": ["sidebarAutoSettleOnMerge", "sidebarAutoSettleAfterDays", "sidebarAutoSettleKeepPullRequests"],
    "titles": ["textGenerationModelSelection", "threadTitleInstructions"],
    "replies": ["responseStreamingMode", "promptSuggestionsEnabled", "idleCompaction"],
    "new-threads": ["defaultModelSelection", "defaultRuntimeMode", "defaultThreadEnvMode", "fallbackModelSelection"],
    "worktrees": ["newWorktreesStartFromOrigin", "worktreeSubmodules", "worktreesDirectory", "fastWorktreeCheckout"],
    "branches": ["branchNamingMode", "branchNamePrefix"],
    "agent-tools": ["enableAgentBrowserAccess", "enableAgentDeviceAccess"],
    "writing": [
      "sourceControlWritingStyle.mode", "sourceControlWritingStyle.followChangeRequestTemplates", "sourceControlWriterModelSelection",
    ],
    "merging": ["pullRequestMergeMethod", "removeAgentCreditsOnMerge"],
    "repositories": ["defaultAutoPull"],
    "guides": ["reviewGuidesEnabled"],
    "cleanup": [
      "storageCleanup.worktreeOnDelete", "storageCleanup.worktreeOnMerge", "storageCleanup.worktreeAfterDays",
      "storageCleanup.worktreeUnchanged", "storageCleanup.worktreeKeepWhen",
    ],
    "artifacts": ["storageCleanup.browserArtifactsAfterDays", "storageCleanup.logsAfterDays", "deleteOldToolCalls"],
    "space": ["storageCleanup"],
  ]

  static let entries: [Entry] = {
    func pane(_ id: String, _ section: String, _ rows: [(String, String, String)]) -> [Entry] {
      rows.map { Entry(id: $0.0, title: $0.1, pane: id, section: section, terms: $0.2) }
    }
    var all = pane("general", "General", [
      ("continueThreadsAfterServerUpdate", "Continue threads after restarts", "resume update crash"),
      ("keepAwakeWhileAgentsWork", "Keep awake while agents work", "sleep lid power"),
      ("backgroundActivity", "Background activity", "battery performance git fetch"),
      ("telemetryTier", "Telemetry", "privacy usage data analytics"), ("agentFeedback.mode", "Agent feedback", "privacy report"),
    ])
    all += pane("connections", "Machines", [("", "Machines", "connect pair server environment")])
    all += pane("notifications", "Notifications", [("", "Notifications", "alerts sound badge")])
    all += pane("threads", "Threads", [
      ("snoozePresets", "Snooze options", "later tomorrow menu"), ("snoozeLimitedThreads", "Snooze until limits reset", "usage limit"),
      ("autoResumeLimitedThreads", "Resume after usage limits", "continue"), ("sidebarAutoSettleOnMerge", "Auto-settle merged threads", "pull request"),
      ("sidebarAutoSettleAfterDays", "Auto-settle inactive threads", "days of inactivity"),
      ("sidebarAutoSettleKeepPullRequests", "Keep threads with a PR", "pull request settle"),
      ("textGenerationModelSelection", "Text generation model", "titles"), ("threadTitleInstructions", "Thread title instructions", "prompt"),
      ("responseStreamingMode", "Response streaming", "paragraphs live"), ("promptSuggestionsEnabled", "Suggest next prompt", "suggestion"),
      ("idleCompaction", "Compact idle threads", "context cache"),
    ])
    all += pane("chat", "Chat", [
      ("followUpBehavior", "Follow-up behavior", "queue steer"), ("defaultModelSelection", "Default model", "new thread agent effort"),
      ("fallbackModelSelection", "Fallback model", "usage limit"), ("defaultRuntimeMode", "Permissions", "supervised full access approve sandbox"),
      ("defaultThreadEnvMode", "Workspace", "worktree local new thread"),
      ("newWorktreesStartFromOrigin", "Start new worktrees from remote", "origin base branch"), ("worktreeSubmodules", "Submodules", "git"),
      ("worktreesDirectory", "Worktree location", "folder directory"), ("fastWorktreeCheckout", "Fast worktree checkout", "clone speed"),
      ("branchNamingMode", "Worktree branch naming", "branches"), ("branchNamePrefix", "Branch prefix", "t3"),
      ("enableAgentBrowserAccess", "Agent browser access", "preview tools"), ("enableAgentDeviceAccess", "Agents can use devices", "simulator phone"),
    ])
    all += pane("threads", "Threads", [("usage.inDetails", "Usage limits in thread details", "card quota remaining")])
    all += pane("changes", "Changes", [
      ("diffSplit", "Side-by-side diffs", "split layout stacked"), ("diffWrap", "Wrap lines in diffs", "word wrap"),
      ("diffIgnoreWhitespace", "Hide whitespace changes", "diff"), ("fileWrap", "Wrap lines in files", "word wrap"),
    ])
    all += pane("projects", "Projects", [
      ("project-overview", "Project name and icon", "rename letters emoji symbol pin archive remove delete folder"),
      ("defaultProjectScripts", "Actions", "scripts run setup settle"), ("trackedFolders", "Repositories", "folders monorepo"),
      ("worktreeLayout", "Worktree layout", "t3.json create remove command approve"),
      ("worktreeCleanup", "Project worktree cleanup", "delete"),
    ])
    all += pane("source-control", "Source Control", [
      ("sourceControlWritingStyle.mode", "Writing style", "commit pull request conventional commits instructions"),
      ("sourceControlWritingStyle.followChangeRequestTemplates", "Follow pull request templates", "template"),
      ("sourceControlWriterModelSelection", "Source control writer model", "commit message"),
      ("pullRequestMergeMethod", "Default merge method", "squash rebase"), ("removeAgentCreditsOnMerge", "Remove agent credits when merging", "co-author"),
      ("defaultAutoPull", "Automatically pull", "sync fetch"), ("reviewGuidesEnabled", "Review guides", "guide pull request"),
    ])
    all += pane("shortcuts", "Shortcuts", [("keybindings", "Keyboard shortcuts", "keys keybindings hotkeys")])
    all += Keys.commands.map { command in
      let keys = Keys.standard.filter { $0.command == command }.compactMap { $0.chord?.value }.joined(separator: " ")
      return Entry(id: "command \(command)", title: Keys.label(command), pane: "shortcuts", section: "Shortcuts", terms: "\(command) \(keys)")
    }
    all += pane("archive", "Archive", [("archive", "Archived threads", "restore unarchive delete")])
    all += pane("storage", "Storage", [
      ("storageCleanup.worktreeOnDelete", "Delete worktrees with deleted threads", "cleanup"),
      ("storageCleanup.worktreeOnMerge", "Delete merged worktrees", "cleanup"),
      ("storageCleanup.worktreeAfterDays", "Delete inactive worktrees", "cleanup days"),
      ("storageCleanup.worktreeUnchanged", "Delete unchanged worktrees", "cleanup"),
      ("storageCleanup.worktreeKeepWhen", "Keep worktrees with local changes", "uncommitted"),
      ("storageCleanup.browserArtifactsAfterDays", "Delete old browser artifacts", "captures"),
      ("storageCleanup.logsAfterDays", "Delete old rotated logs", "cleanup"), ("storageCleanup", "Delete now", "cleanup run database size disk space"),
      ("deleteOldToolCalls", "Delete old tool calls", "database"),
    ])
    all += pane("diagnostics", "Diagnostics", [
      ("diagnostics", "Diagnostics", "processes connection version logs report traces cpu memory"),
    ])
    return all
  }()
}

/// What the search found, in place of the pane.
struct Results: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    let found = Search.results(Store.shared.query, in: Search.entries)
    if found.isEmpty {
      ContentUnavailableView.search(text: Store.shared.query).frame(maxHeight: .infinity)
    } else {
      List(found) { entry in
        Button {
          open(entry)
        } label: {
          LabeledContent(entry.title) { Text(entry.section).foregroundStyle(.secondary) }.contentShape(.rect)
        }
        .buttonStyle(.plain)
      }
      .scrollContentBackground(.hidden)
    }
  }

  private func open(_ entry: Entry) {
    let store = Store.shared
    store.query = ""
    store.found = entry.id.hasPrefix("command ") ? nil : entry.id
    if entry.id.hasPrefix("command ") { store.keyQuery = String(entry.id.dropFirst("command ".count)) }
    model.settingsPane = entry.pane
  }
}
