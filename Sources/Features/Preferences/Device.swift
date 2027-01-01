import O2Core
import Observation
import SwiftUI
import T3Kit

/// What other parts of the app keep on this Mac in UserDefaults: how diffs look and what a follow-up does.
@Observable final class Device {
  static let shared = Device()

  /// What was changed since the app opened. A test run keeps it here only.
  private var changed: [String: JSON] = [:]

  subscript(key: String) -> JSON? {
    get {
      if let value = changed[key] { return value }
      return switch UserDefaults.standard.object(forKey: key) {
      case let value as Bool: .bool(value)
      case let value as String: .string(value)
      default: DeviceSetting.named(key)?.fallback
      }
    }
    set {
      changed[key] = newValue
      guard !AppModel.isStudio, let newValue else { return }
      if let flag = newValue.bool { UserDefaults.standard.set(flag, forKey: key) } else { UserDefaults.standard.set(newValue.string, forKey: key) }
    }
  }

  /// What T3 Code on this Mac has for these, as the value until one is chosen here. Registered
  /// defaults are read by every part of the app and never written to disk.
  static func seed() { UserDefaults.standard.register(defaults: defaults(from: { Choices.shared[$0] })) }

  /// T3's names and values (`diffLayout`, `wordWrap`) under the keys this app reads.
  static func defaults(from t3: (String) -> JSON?) -> [String: Any] {
    var out: [String: Any] = [:]
    if let layout = t3("diffLayout")?.string { out["diffSplit"] = layout == "split" }
    if let wraps = t3("wordWrap")?.bool { (out["diffWrap"], out["fileWrap"]) = (wraps, wraps) }
    for name in ["diffIgnoreWhitespace", "diffFilesCollapsed"] { out[name] = t3(name)?.bool }
    if let behavior = t3("followUpBehavior")?.string, ["queue", "steer"].contains(behavior) { out["followUpBehavior"] = behavior }
    return out
  }
}

/// A setting of this Mac that has a default to go back to.
struct DeviceSetting {
  let name: String
  let title: String
  let fallback: JSON
  /// Kept by `Device`, not by `Choices`.
  var isDevice = false

  static let all: [DeviceSetting] = [
    .init(name: "boringSidebarEnabled", title: "Group by project", fallback: false),
    .init(name: "sidebarWorkingShelfEnabled", title: "Working section", fallback: true),
    .init(name: "usageLimitsShowUsed", title: "Show usage consumed", fallback: false),
    .init(name: "sidebarProjectSortOrder", title: "Project order", fallback: "updated_at"),
    .init(name: "sidebarProjectGroupingMode", title: "Matching projects", fallback: "repository"),
    .init(name: "proactivePanelsEnabled", title: "Open subagents and changes automatically", fallback: false),
    .init(name: "pullRequestLinksOpenInApp", title: "Pull requests open here", fallback: true),
    .init(name: "sideThreadOpenTarget", title: "Side chats open in", fallback: "panel"),
    .init(name: "row.branch", title: "Branch under a title", fallback: false),
    .init(name: "row.machine", title: "Machine under a title", fallback: true),
    .init(name: "row.pullRequest", title: "Pull requests under a title", fallback: true),
    .init(name: "row.agent", title: "Agent under a title", fallback: true),
    .init(name: "confirmThreadUnpin", title: "Ask before unpinning a thread", fallback: false),
    .init(name: "confirmThreadArchive", title: "Ask before archiving a thread", fallback: false),
    .init(name: "confirmThreadDelete", title: "Ask before deleting a thread", fallback: true),
    .init(name: "confirmTerminalClose", title: "Ask before closing a terminal", fallback: true),
    .init(name: "sendShortcut", title: "Send with", fallback: "enter"),
    .init(name: "showSkillsInSlashMenu", title: "Skills in the / menu", fallback: true),
    .init(name: "textSize", title: "Text size", fallback: 14),
    .init(name: "chatWidth", title: "Message width", fallback: "comfortable"),
    .init(name: "toolCallVisibility", title: "Tool calls", fallback: "showAll"),
    .init(name: "openThreadsAtLastUserMessage", title: "Open threads at your last message", fallback: false),
    .init(name: "followUpBehavior", title: "Follow-up behavior", fallback: "steer", isDevice: true),
    .init(name: "diffSplit", title: "Side-by-side diffs", fallback: false, isDevice: true),
    .init(name: "diffFilesCollapsed", title: "Start with files folded", fallback: true, isDevice: true),
    .init(name: "diffWrap", title: "Wrap lines in diffs", fallback: true, isDevice: true),
    .init(name: "diffIgnoreWhitespace", title: "Hide whitespace changes", fallback: true, isDevice: true),
    .init(name: "fileWrap", title: "Wrap lines in files", fallback: true, isDevice: true),
  ]

  static func named(_ name: String) -> DeviceSetting? { all.first { $0.name == name } }

  /// Those that are not at their default, by name, as the confirmation lists them.
  static func changed(_ value: (DeviceSetting) -> JSON?) -> [DeviceSetting] {
    all.filter { setting in value(setting).map { $0 != setting.fallback } ?? false }
  }

  private var value: JSON? { isDevice ? Device.shared[name] : Choices.shared[name] }
  var isChanged: Bool { value.map { $0 != fallback } ?? false }

  static var changedNow: [DeviceSetting] { changed(\.value) }

  func reset() {
    if isDevice {
      Device.shared[name] = fallback
    } else {
      Choices.shared[name] = nil
      // T3 Code on this Mac can still say otherwise, and then the default has to be said.
      if isChanged { Choices.shared[name] = fallback }
    }
  }
}

/// T3's "Restore device defaults", which says what it will change before it does.
struct RestoreDefaults: View {
  @State private var isAsking = false

  var body: some View {
    let changed = DeviceSetting.changedNow
    let hasCard = !Choices.shared.hasDefaultCard
    let names = changed.map(\.title) + (hasCard ? ["Thread details"] : [])
    LabeledContent {
      Button("Restore Defaults…") { isAsking = true }.disabled(names.isEmpty)
    } label: {
      Text("Restore defaults")
      Text(names.isEmpty ? "The settings kept on this Mac are at their defaults." : "\(names.count) setting\(names.count == 1 ? "" : "s") on this Mac \(names.count == 1 ? "is" : "are") changed.")
    }
    .id("restore-defaults")
    .confirmationDialog("Restore defaults on this Mac?", isPresented: $isAsking) {
      Button("Restore Defaults", role: .destructive) {
        changed.forEach { $0.reset() }
        if hasCard { Choices.shared.resetCard() }
      }
    } message: {
      Text("This changes \(names.joined(separator: ", ")). Settings of your machines stay as they are.")
    }
  }
}
