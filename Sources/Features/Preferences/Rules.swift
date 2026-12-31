import T3Kit

/// How T3 reads and writes what a server keeps (scopedSettings.ts, projectSettings.ts).
/// A path is T3's name for a setting, with a dot for a field of one: `storageCleanup.logsAfterDays`.
enum Rules {
  /// What a server means by leaving a setting out.
  static let defaults: JSON = [
    "continueThreadsAfterServerUpdate": true, "keepAwakeWhileAgentsWork": true, "enableAgentBrowserAccess": true,
    "enableAgentDeviceAccess": false, "enablePreviewTunnel": true, "snoozeLimitedThreads": false, "autoResumeLimitedThreads": false,
    "sidebarAutoSettleAfterDays": 7, "sidebarAutoSettleOnMerge": true, "sidebarAutoSettleKeepPullRequests": false,
    "responseStreamingMode": "paragraph", "promptSuggestionsEnabled": true, "backgroundCompactionEnabled": false,
    "fastWorktreeCheckout": false, "deleteOldToolCalls": false, "workflowsEnabled": false, "threadGroupsEnabled": false, "workflowSkippedRunsKept": 500,
    "threadTitleInstructions": "", "defaultModelSelection": .null, "fallbackModelSelection": .null,
    "defaultRuntimeMode": "full-access", "defaultThreadEnvMode": .null, "newWorktreesStartFromOrigin": true,
    "worktreeSubmodules": .null, "worktreesDirectory": "", "addProjectBaseDirectory": "", "ghqCloneLayout": false,
    "branchNamingMode": "static", "branchNamePrefix": "t3", "branchNameInstructions": "", "defaultAutoPull": false,
    "removeAgentCreditsOnMerge": false, "pullRequestMergeMethod": .null, "sourceControlWriterModelSelection": .null,
    "reviewGuidesEnabled": false, "reviewGuideModelSelection": .null, "reviewGuideInstructions": "",
    "idleCompaction": "onReturn", "agentFeedback": ["mode": "on-request"],
    "sourceControlWritingStyle": ["mode": "repo_conventions", "customInstructions": "", "followChangeRequestTemplates": true],
    "storageCleanup": [
      "worktreeKeepWhen": "uncommitted-changes", "worktreeAfterDays": .null, "worktreeSettledAfterDays": .null,
      "worktreeOnMerge": false, "worktreeOnDelete": false, "worktreeUnchanged": false, "browserArtifactsAfterDays": .null,
      "logsAfterDays": .null,
    ],
    "worktreeCleanup": .null, "snoozePresets": [
      ["kind": "after", "minutes": 60], ["kind": "after", "minutes": 180], ["kind": "at", "day": "today", "time": "18:00"],
      ["kind": "at", "day": "tomorrow", "time": "09:00"], ["kind": "at", "day": "monday", "time": "09:00"],
    ],
    "backgroundActivity": ["schemaVersion": 1, "profile": "balanced", "overrides": [:]],
  ]

  /// The settings a project may have of its own.
  static let projectKeys: Set = [
    "worktreeCleanup", "defaultModelSelection", "defaultRuntimeMode", "defaultThreadEnvMode", "newWorktreesStartFromOrigin",
    "worktreeSubmodules", "defaultAutoPull", "defaultProjectScripts", "enableAgentBrowserAccess", "enableAgentDeviceAccess",
    "textGenerationModelSelection", "threadTitleInstructions", "sourceControlWriterModelSelection", "reviewGuideModelSelection",
    "reviewGuideInstructions", "sourceControlWritingStyle", "removeAgentCreditsOnMerge", "branchNamingMode", "branchNamePrefix",
    "branchNameInstructions", "pullRequestMergeMethod", "sidebarAutoSettleOnMerge", "sidebarAutoSettleAfterDays",
    "sidebarAutoSettleKeepPullRequests", "continueThreadsAfterServerUpdate", "responseStreamingMode",
  ]
  /// The ones where null is a choice of the project's own, not "use the machine's".
  private static let nullable: Set = [
    "defaultModelSelection", "sourceControlWriterModelSelection", "reviewGuideModelSelection", "pullRequestMergeMethod",
    "sidebarAutoSettleAfterDays",
  ]
  /// Objects the server changes one field at a time.
  private static let partial: Set = ["storageCleanup", "sourceControlWritingStyle", "agentFeedback"]

  static func override(_ key: String, in settings: JSON, project: String) -> JSON? {
    settings["projectSettingsOverrides"]?[project]?[key]
  }

  /// The value in effect: the project's own, else the machine's, else T3's default.
  static func value(_ path: String, in settings: JSON, project: String? = nil) -> JSON {
    var names = path.split(separator: ".").map(String.init)
    let top = names.removeFirst()
    // A machine with a cleanup policy of its own keeps the worktree rules there.
    if project == nil, top == "storageCleanup", let field = names.first, field.hasPrefix("worktree"),
      settings["worktreeCleanup"].map({ !$0.isNull }) == true {
      return cleanup(settings)[field] ?? .null
    }
    var fallback = defaults[top] ?? .null
    var current = project.flatMap { override(top, in: settings, project: $0) } ?? settings[top] ?? fallback
    for name in names {
      fallback = fallback[name] ?? .null
      current = current[name] ?? fallback
    }
    return current
  }

  /// The change that sets a value, for the machine or for one project.
  static func patch(_ path: String, to value: JSON, in settings: JSON, project: String? = nil) -> JSON {
    let names = path.split(separator: ".").map(String.init)
    let (top, field) = (names[0], names.count > 1 ? names[1] : nil)
    guard let project else {
      var patch: [String: JSON] = [top: field.map { .object([$0: value]) } ?? value]
      // A machine with a cleanup policy of its own reads the rules from there.
      if top == "storageCleanup", let field, field.hasPrefix("worktree"), settings["worktreeCleanup"].map({ !$0.isNull }) == true {
        patch["worktreeCleanup"] = ["mode": "custom", "rules": cleanup(settings).setting(field, value)]
      }
      return .object(patch)
    }
    var entry = settings["projectSettingsOverrides"]?[project]?.object ?? [:]
    if let field {
      entry[top] = self.value(top, in: settings, project: project).setting(field, value)
    } else if value.isNull, !nullable.contains(top) {
      entry[top] = nil
    } else {
      entry[top] = value
    }
    return overrides(entry, project: project)
  }

  /// Back to T3's default, or for a project back to what its machine says.
  static func reset(_ path: String, in settings: JSON, project: String? = nil) -> JSON {
    let names = path.split(separator: ".").map(String.init)
    let top = names[0]
    guard let project else { return patch(path, to: value(path, in: [:]), in: settings) }
    var entry = settings["projectSettingsOverrides"]?[project]?.object ?? [:]
    let inherited = value(top, in: settings)
    if names.count > 1, let own = entry[top] {
      let kept = own.setting(names[1], value(path, in: settings))
      entry[top] = kept == inherited ? nil : kept
    } else {
      entry[top] = nil
    }
    return overrides(entry, project: project)
  }

  /// A project's entry is replaced whole, and null takes an empty one away.
  private static func overrides(_ entry: [String: JSON], project: String) -> JSON {
    ["projectSettingsOverrides": .object([project: entry.isEmpty ? .null : .object(entry)])]
  }

  /// The settings as they will be once the server takes the change.
  static func applying(_ patch: JSON, to settings: JSON) -> JSON {
    var result = settings.object ?? [:]
    for (key, value) in patch.object ?? [:] {
      if key == "projectSettingsOverrides" {
        var entries = result[key]?.object ?? [:]
        for (project, entry) in value.object ?? [:] { entries[project] = entry.isNull ? nil : entry }
        result[key] = .object(entries)
      } else if partial.contains(key), let fields = value.object {
        var merged = (result[key] ?? defaults[key])?.object ?? [:]
        for (name, field) in fields { merged[name] = field }
        result[key] = .object(merged)
      } else {
        result[key] = value
      }
    }
    return .object(result)
  }

  /// A server that doesn't know a setting leaves it out of its answer.
  static func dropped(_ patch: JSON, by saved: JSON) -> Bool {
    (patch.object ?? [:]).contains { key, value in
      key != "projectSettingsOverrides" && saved[key] == nil && value != defaults[key]
    }
  }

  /// The worktree cleanup rules in effect.
  static func cleanup(_ settings: JSON, project: String? = nil) -> JSON {
    let policy = value("worktreeCleanup", in: settings, project: project)
    if policy["mode"]?.string == "custom", let rules = policy["rules"] { return rules }
    let storage = value("storageCleanup", in: settings)
    var rules: [String: JSON] = ["worktreeKeepWhen": storage["worktreeKeepWhen"] ?? "uncommitted-changes"]
    let off = policy["mode"]?.string == "off"
    for key in ["worktreeAfterDays", "worktreeSettledAfterDays"] { rules[key] = off ? .null : storage[key] ?? .null }
    for key in ["worktreeOnMerge", "worktreeOnDelete", "worktreeUnchanged"] { rules[key] = off ? false : storage[key] ?? false }
    return .object(rules)
  }

  /// The value all of them share, or nil when they differ.
  static func common(_ values: [JSON]) -> JSON? {
    values.dropFirst().allSatisfy { $0 == values.first } ? values.first : nil
  }

  /// Whether an administrator locked this setting, something in it, or what holds it.
  static func isLocked(_ path: String, by locked: [String]) -> Bool {
    locked.contains { $0 == path || $0.hasPrefix(path + ".") || path.hasPrefix($0 + ".") }
  }

  /// What to say when some machines did not take a change.
  static func failure(failed: [(name: String, reason: String)], saved: [String]) -> String? {
    guard let first = failed.first else { return nil }
    if failed.count == 1, saved.isEmpty { return "The settings could not be saved. \(first.reason)" }
    var lines = ["Not saved on \(failed.count) machine\(failed.count == 1 ? "" : "s")."]
    lines += failed.map { "\($0.name): \($0.reason)" }
    if !saved.isEmpty { lines.append("Saved on: \(saved.joined(separator: ", ")).") }
    return lines.joined(separator: "\n")
  }
}

extension JSON {
  /// The object with one field set.
  func setting(_ name: String, _ value: JSON) -> JSON {
    var fields = object ?? [:]
    fields[name] = value
    return .object(fields)
  }
}
