import AppKit
import O2Core
import SwiftUI
import T3Kit

extension Notification.Name {
  static let selectRequest = Self("o2.selectRequest")
  static let requestTab = Self("o2.requestTab")
  static let requestErrand = Self("o2.requestErrand")
  static let stepConversation = Self("o2.stepConversation")
  static let commentOnLines = Self("o2.commentOnLines")
  static let mergeRequest = Self("o2.mergeRequest")
  static let listStep = Self("o2.pullRequestList")
}

package enum PullRequestsFeature: FeatureModule {
  static var selected: Request?
  /// How many conversations the diff on screen has, for the menu.
  static var conversations = 0
  /// Answers the studio lays over the server's, so what needs write access can be looked at without it.
  /// With `offline` they are the only answers, and nothing is read from the host.
  static var fakes = JSON.null

  static func read(_ method: String, _ input: JSON, from connection: Connection) async throws -> JSON {
    let fake = fakes[method] ?? .null
    // So a studio run can look at a read that failed.
    if let refusal = fake["refuse"]?.string { throw ConnectionError.rejected(["message": JSON(refusal)]) }
    if fakes.has("offline") { return fake.isNull ? [:] : fake }
    return try await connection.call("pullRequests." + method, input, limit: .seconds(60)).laid(under: fake)
  }

  private static func current(_ model: AppModel) -> Request? {
    if model.showsInspector, let panel = model.panels.selected, panel.kind == .pullRequest,
      let data = try? JSON.parse(panel.value) { return Request(data) }
    return model.destination == .page(.pullRequests) ? selected : nil
  }

  package static func add(to app: inout Extensions) {
    app.page(.pullRequests) { ListPage() }
    app.panel(.pullRequest) { panel in Group {
      if let data = try? JSON.parse(panel.value), let ref = Request(data) {
        Detail(ref: ref)
      } else {
        ContentUnavailableView("Invalid Pull Request", systemImage: "link.badge.plus", description: Text("Open a pull request from the list or a message."))
      }
    } }
    app.detailRows.append(DetailRow("pullRequests", in: .git, order: 20, item: .branch) { LinkedRequests(thread: $0).id($0.ref) })
    app.overlay { RequestLinkingHost() }
    app.commands.append(AppCommand("pullRequest.link", "Link Pull Request…", symbol: "arrow.triangle.pull", menu: .thread, group: 42,
                                   isAvailable: { $0.selectedThread != nil }) { RequestLinking.shared.thread = $0.selectedThread })
    app.pullRequestPanel = { url, model in
      guard let data = Request.parse(url) else { return nil }
      let projects = model.servers.flatMap(\.shell.projects).map { (id: $0.id, server: $0.serverId, repository: $0.repository) }
      let thread = model.selectedThread?.projectRef
      guard let project = Request.home(of: data, among: projects, beside: thread.map { (project: $0.id, server: $0.server) }),
        let ref = Request(data.adding(["projectId": JSON(project.id)]), server: project.server) else { return nil }
      return ref.panel
    }
    app.linkHandlers.append { url, model in
      guard Choices.shared.opensPullRequestsHere, let panel = Extensions.app.pullRequestPanel?(url, model) else { return false }
      model.show(panel)
      return true
    }
    app.commands.append(AppCommand("pullRequest.copyNumber", "Copy Pull Request Number", symbol: "number", menu: .edit,
                                   shortcut: .init("k", [.command, .shift]), isAvailable: { current($0) != nil }) { model in
      if let ref = current(model) { copy(ref.label) }
    })
    for (id, title, symbol, key, direction) in [("next", "Next Conversation", "chevron.down", "\u{F701}", 1),
                                                ("previous", "Previous Conversation", "chevron.up", "\u{F700}", -1)] {
      app.commands.append(AppCommand("pullRequest.\(id)Conversation", title, symbol: symbol, menu: .go, group: 2,
                                     shortcut: .init(key, [.command, .option]), isAvailable: { _ in conversations > 0 }) { _ in
        NotificationCenter.default.post(name: .stepConversation, object: direction)
      })
    }
    app.commands.append(AppCommand("pullRequests.open", "Pull Requests", symbol: Page.pullRequests.symbol, menu: .go) {
      $0.destination = .page(.pullRequests)
    })
    app.studioSteps["pr-list"] = { value, _, _ in NotificationCenter.default.post(name: .listStep, object: value) }
    app.studioSteps["pr"] = { value, _, _ in NotificationCenter.default.post(name: .selectRequest, object: value) }
    app.studioSteps["pr-tab"] = { value, _, _ in NotificationCenter.default.post(name: .requestTab, object: value) }
    // The actions menu can't be opened in a test run, so its handoffs are asked for by name.
    app.studioSteps["pr-do"] = { value, _, _ in NotificationCenter.default.post(name: .requestErrand, object: value) }
    // Lines can't be dragged over in a test run either, nor a row's menu opened.
    app.studioSteps["pr-comment"] = { value, _, _ in
      let rows = value.split(separator: "-").compactMap { Int($0) }
      if let first = rows.first, let last = rows.last, first <= last {
        NotificationCenter.default.post(name: .commentOnLines, object: first...last)
      }
    }
    app.studioSteps["pr-merge"] = { value, _, _ in NotificationCenter.default.post(name: .mergeRequest, object: Int(value)) }
    // The Markdown field with the keyboard, in the window or a sheet, which a test run never opens.
    func field() -> MarkdownTextView? { NSApp.windows.reversed().lazy.compactMap { $0.firstResponder as? MarkdownTextView }.first }
    // The words of a Markdown field, typed where the caret is; \n starts a line.
    app.studioSteps["pr-type"] = { value, _, _ in
      guard let field = field() else { return print("no Markdown field") }
      field.insertText(value.replacing("\\n", with: "\n"), replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    // A key pressed in it, as AppKit hands it over: down, up, return, tab, esc, cmd-return or cmd-z.
    app.studioSteps["pr-key"] = { value, _, _ in
      guard let field = field(), let window = field.window else { return print("no Markdown field") }
      if value == "cmd-z" { field.undoManager?.undo(); return }
      let keys: [String: (UInt16, String)] = ["down": (125, "\u{F701}"), "up": (126, "\u{F700}"), "return": (36, "\r"), "tab": (48, "\t"), "esc": (53, "\u{1B}")]
      let command = value.hasPrefix("cmd-")
      guard let key = keys[String(command ? value.dropFirst(4) : value[...])], let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: command ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: key.1, charactersIgnoringModifiers: key.1, isARepeat: false, keyCode: key.0)
      else { return print("no such key") }
      if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
    }
    app.studioSteps["pr-field"] = { value, _, _ in
      guard let field = field() else { return print("[\(value)] no Markdown field") }
      print("[\(value)] text \(field.string.debugDescription) | caret \(field.selectedRange().location) | list \(field.studio)")
    }
    // A popover is drawn apart from the window here, so it takes the app's look, not the window's.
    app.studioSteps["pr-look"] = { value, _, _ in NSApp.appearance = NSAppearance(named: value == "dark" ? .darkAqua : .aqua) }
    app.studioSteps["pr-fake"] = { value, _, _ in
      fakes = (try? JSON.parse(String(contentsOfFile: value, encoding: .utf8))) ?? .null
    }
  }
}

extension Request {
  @MainActor var panel: Panel { Panel(.pullRequest, id, title: label) }
}

private func copy(_ value: String) {
  NSPasteboard.general.clearContents()
  NSPasteboard.general.setString(value, forType: .string)
}

struct RequestLinks: View {
  let ref: Request
  let data: JSON
  var body: some View {
    if let url = data.webURL {
      Button("Open in Browser", systemImage: "safari") { NSWorkspace.shared.open(url) }
      Button("Copy Link", systemImage: "link") { copy(url.absoluteString) }
    }
    Button("Copy Number", systemImage: "number") { copy(ref.label) }
  }
}
