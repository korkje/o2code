import Foundation
import Observation
import T3Kit

/// What a person chose for this Mac, by the names T3 Code keeps the same things under. Whatever
/// isn't chosen here is as T3 Code on this Mac has it, and otherwise T3's default.
@Observable package final class Choices {
  package enum SendKey: String, CaseIterable { case enter, commandForSeveralLines = "mod-enter-multiline", command = "mod-enter" }
  package enum ChatWidth: String, CaseIterable { case comfortable, wide, full }
  package enum ProjectOrder: String, CaseIterable { case recent = "updated_at", created = "created_at", name }

  /// Which projects are listed as one: all of a repository, those at the same place in it, or none.
  package enum ProjectGrouping: String, CaseIterable { case repository, folder = "repository_path", separate }

  package static let shared = Choices(own: AppModel.isStudio ? [:] : saved(), t3: fromT3()) { value in
    if !AppModel.isStudio { UserDefaults.standard.set(value.serialized(), forKey: key) }
  }
  private static let key = "choices"

  private var own: JSON
  private let t3: JSON
  @ObservationIgnored private let save: (JSON) -> Void

  init(own: JSON, t3: JSON, save: @escaping (JSON) -> Void = { _ in }) {
    (self.own, self.t3, self.save) = (own, t3, save)
  }

  package subscript(name: String) -> JSON? {
    get { own[name] ?? t3[name] }
    set {
      var fields = own.object ?? [:]
      fields[name] = newValue
      own = .object(fields)
      save(own)
    }
  }

  private func flag(_ name: String, _ fallback: Bool) -> Bool { self[name]?.bool ?? fallback }
  private func pick<Value: RawRepresentable>(_ name: String, _ fallback: Value) -> Value where Value.RawValue == String {
    self[name]?.string.flatMap(Value.init) ?? fallback
  }

  // MARK: Writing

  package var sendKey: SendKey {
    get { pick("sendShortcut", .enter) }
    set { self["sendShortcut"] = JSON(newValue.rawValue) }
  }
  /// Whether Return alone starts a new line in this text, and ⌘Return sends it.
  package func sendNeedsCommand(_ text: String) -> Bool {
    switch sendKey {
    case .enter: false
    case .commandForSeveralLines: text.contains(where: \.isNewline)
    case .command: true
    }
  }
  package var showsSkillsInSlashMenu: Bool { flag("showSkillsInSlashMenu", true) }

  // MARK: Reading

  package var chatWidth: ChatWidth {
    get { pick("chatWidth", .comfortable) }
    set { self["chatWidth"] = JSON(newValue.rawValue) }
  }
  package var toolCalls: Transcript.ToolCalls {
    get { pick("toolCallVisibility", .all) }
    set { self["toolCallVisibility"] = JSON(newValue.rawValue) }
  }
  /// What is used of a usage limit, in place of what is left.
  package var showsUsedLimits: Bool {
    get { flag("usageLimitsShowUsed", false) }
    set { self["usageLimitsShowUsed"] = .bool(newValue) }
  }
  package var opensAtLastMessage: Bool { flag("openThreadsAtLastUserMessage", false) }

  package static let textSizes = 11.0...20.0
  /// The size of messages, here and in the message box.
  package var textSize: Double {
    get { min(max(self["textSize"]?.number ?? 14, Self.textSizes.lowerBound), Self.textSizes.upperBound) }
    set { self["textSize"] = .number(min(max(newValue, Self.textSizes.lowerBound), Self.textSizes.upperBound)) }
  }

  // MARK: Sidebar

  /// Active threads in a folder for each project, which leaves no place for a Working section.
  package var groupsByProject: Bool { flag("boringSidebarEnabled", false) }
  package var showsWorkingSection: Bool { !groupsByProject && flag("sidebarWorkingShelfEnabled", true) }
  package var projectOrder: ProjectOrder {
    get { pick("sidebarProjectSortOrder", .recent) }
    set { self["sidebarProjectSortOrder"] = JSON(newValue.rawValue) }
  }
  package var rowShowsBranch: Bool { flag("row.branch", false) }
  package var rowShowsMachine: Bool { flag("row.machine", true) }
  package var rowShowsAgent: Bool { flag("row.agent", true) }
  package var rowShowsPullRequest: Bool { flag("row.pullRequest", true) }
  package var rowShowsIssues: Bool { flag("row.issues", true) }
  /// Terminals in which something runs, and subagents.
  package var rowShowsActivity: Bool { flag("row.activity", true) }

  /// The buttons at the bottom of the sidebar that someone took away.
  package var hiddenPages: Set<Page> {
    get { Set((self["sidebarHiddenPages"]?.array ?? []).compactMap { $0.string.flatMap(Page.init) }) }
    set { self["sidebarHiddenPages"] = .array(newValue.map { JSON($0.rawValue) }.sorted { $0.string! < $1.string! }) }
  }

  package var projectGrouping: ProjectGrouping {
    get { pick("sidebarProjectGroupingMode", .repository) }
    set { self["sidebarProjectGroupingMode"] = JSON(newValue.rawValue) }
  }

  // MARK: Beside the thread

  /// Subagents, pull requests and larger changes open on their own.
  package var opensNews: Bool { flag("proactivePanelsEnabled", false) }
  package var opensPullRequestsHere: Bool { flag("pullRequestLinksOpenInApp", true) }
  package var sideChatsOpenBeside: Bool {
    get { self["sideThreadOpenTarget"]?.string != "main" }
    set { self["sideThreadOpenTarget"] = newValue ? "panel" : "main" }
  }

  // MARK: Questions

  package var asksBeforeUnpinning: Bool { flag("confirmThreadUnpin", false) }
  package var asksBeforeArchiving: Bool { flag("confirmThreadArchive", false) }
  package var asksBeforeDeleting: Bool { flag("confirmThreadDelete", true) }
  package var asksBeforeClosingTerminal: Bool { flag("confirmTerminalClose", true) }

  // MARK: Where they are kept

  private static func saved() -> JSON { UserDefaults.standard.string(forKey: key).flatMap { try? JSON.parse($0) } ?? [:] }

  private static func fromT3() -> JSON {
    // A test run reads only the folder it was given, never the person's own.
    let home = ProcessInfo.processInfo.environment["O2_T3_HOME"].map { URL(filePath: $0) }
      ?? (AppModel.isStudio ? nil : URL.homeDirectory.appending(path: ".t3"))
    guard let home, let text = try? String(contentsOf: home.appending(path: "userdata/client-settings.json"), encoding: .utf8),
      let file = try? JSON.parse(text) else { return [:] }
    return file["settings"] ?? file
  }
}
