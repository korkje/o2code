import O2Core
import SwiftUI
import T3Kit

/// Writing, reading, and what new threads start with.
struct ChatPane: View {
  var body: some View {
    Pane { servers in
      let targets = servers.targets
      Page {
        Section { MessageBoxRows(); FollowUps() } header: { Text("Message Box") } footer: { Text("Kept on this Mac.") }.jumpSection("writing-messages")
        Section { ReadingRows() } header: { Text("Reading") } footer: { Text("Kept on this Mac.") }.jumpSection("reading")
        Section { BesideRows() } header: { Text("Beside the Thread") } footer: { Text("Kept on this Mac.") }.jumpSection("beside")
        Section {
          NewThreadRows(targets: targets)
          ModelSetting(
            path: "fallbackModelSelection", title: "Fallback model",
            note: "Used for new threads when the default model’s provider is out of usage.", none: "None", targets: targets)
        } header: {
          Text("New Threads")
        } footer: {
          Text("New threads start with these, also those that agents start.")
        }
        .jumpSection("new-threads")
        Section("Worktrees") {
          WorktreeRows(targets: targets)
          Line(
            path: "worktreesDirectory", title: "Worktree location",
            note: "Folder where new worktrees are created. Leave empty to use T3’s own folder.", prompt: "T3’s folder", targets: targets)
          Flag(
            path: "fastWorktreeCheckout", title: "Fast worktree checkout (beta)",
            note: "On a Mac, clones new worktrees from a cached checkout.", targets: targets)
        }
        .jumpSection("worktrees")
        Section("Branches") {
          BranchRows(targets: targets)
        }
        .jumpSection("branches")
        Section("Agent Tools") {
          AgentToolRows(targets: targets)
        }
        .jumpSection("agent-tools")
      }
    }
  }
}

/// Kept on this Mac, where the message box reads it.
private struct FollowUps: View {
  var body: some View {
    DeviceRow(
      name: "followUpBehavior", title: "Follow-up behavior",
      note: "Queue follow-ups while the agent runs, or steer the current run. \(Choices.shared.sendKey == .command ? "⇧⌘Return" : "⌘Return") does the opposite for one message."
    ) {
      Picker("Follow-up behavior", selection: Binding(get: { Device.shared["followUpBehavior"]?.string ?? "steer" }, set: { Device.shared["followUpBehavior"] = .string($0) })) {
        Text("Queue").tag("queue")
        Text("Steer").tag("steer")
      }
      .pickerStyle(.segmented).fixedSize()
    }
  }
}

/// The defaults of a new thread, which a project can have its own of.
struct NewThreadRows: View {
  let targets: [Target]

  private static let modes: [(String, RuntimeMode, String)] = [
    ("Supervised", .askFirst, "Ask before commands and file changes."),
    ("Auto-accept edits", .acceptEdits, "Approve edits by itself, ask before other actions."),
    ("Auto", .auto, "Supported providers approve routine actions; others still ask."),
    ("Full Access", .fullAccess, "Allow commands and edits without asking."),
  ]

  var body: some View {
    ModelSetting(path: "defaultModelSelection", title: "Default model", note: "Used for new threads.", none: "Automatic", targets: targets)
    Permissions(targets: targets)
    Choice(
      path: "defaultThreadEnvMode", title: "Workspace",
      note: "Where new threads start. Project default follows the project’s t3.json, else its own folder.", targets: targets,
      options: [("Project Default", .null), ("Local", "local"), ("New Worktree", "worktree")])
  }

  private struct Permissions: View {
    let targets: [Target]

    var body: some View {
      let ceiling = targets.compactMap { target in
        Store.shared.configs[target.server.id]?["managedPolicy"]?["limits"]?["maxRuntimeMode"]?.string.flatMap(RuntimeMode.init)
      }.compactMap(RuntimeMode.allCases.firstIndex).min()
      let allowed = NewThreadRows.modes.filter { mode in ceiling.map { RuntimeMode.allCases.firstIndex(of: mode.1)! <= $0 } ?? true }
      let shown = targets.first.map { Rules.value("defaultRuntimeMode", in: Store.shared.settings(of: $0.server), project: $0.project).string }
      let note = NewThreadRows.modes.first { $0.1.rawValue == shown }?.2 ?? ""
      Choice(
        path: "defaultRuntimeMode", title: "Permissions",
        note: ceiling == nil ? note : note + " An administrator limits what can be chosen.", targets: targets,
        options: allowed.map { ($0.0, .string($0.1.rawValue)) })
    }
  }
}

struct WorktreeRows: View {
  let targets: [Target]

  var body: some View {
    Flag(
      path: "newWorktreesStartFromOrigin", title: "Start new worktrees from remote",
      note: "Use the latest commit of the base branch on the remote. Falls back to the local branch.", targets: targets)
    Choice(
      path: "worktreeSubmodules", title: "Submodules", note: "Which submodules a new worktree checks out.", targets: targets,
      options: [("Project Default", .null), ("Recursive", "recursive"), ("Top Level Only", "top-level"), ("Skip", "none")])
  }
}

struct BranchRows: View {
  let targets: [Target]

  var body: some View {
    let modes = targets.map { Rules.value("branchNamingMode", in: Store.shared.settings(of: $0.server), project: $0.project) }
    let mode = Rules.common(modes)?.string
    Choice(
      path: "branchNamingMode", title: "Worktree branch naming", note: "How new worktree branches are named from your first message.",
      targets: targets,
      options: [("Static Prefix", "static"), ("Semantic Prefix", "semantic"), ("Custom Instructions", "custom")])
    if mode != "custom" {
      Line(
        path: "branchNamePrefix", title: "Branch prefix", note: "For example, t3 gives t3/add-search. Leave empty for none.",
        targets: targets)
    }
    if mode == "custom" {
      Paragraph(
        path: "branchNameInstructions", title: "Branch naming instructions",
        note: "Added to the naming prompt. The model returns the whole branch name.", targets: targets)
    }
  }
}

struct AgentToolRows: View {
  let targets: [Target]

  var body: some View {
    Flag(
      path: "enableAgentBrowserAccess", title: "Agent browser access",
      note: "Agents can open and use pages in T3 Code’s browser.", targets: targets)
    Flag(
      path: "enableAgentDeviceAccess", title: "Agents can use devices",
      note: "Agents can use simulators and devices set up in T3 Code.", targets: targets)
  }
}
