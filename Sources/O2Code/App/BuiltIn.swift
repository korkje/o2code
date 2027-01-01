import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The commands, settings and details that belong to the window itself.
enum BuiltIn: FeatureModule {
  static func add(to app: inout Extensions) {
    app.settings.append(SettingsPane("connections", title: "Machines", symbol: "desktopcomputer", order: 80) { MachinesPane() })
    app.settingsEntries += [
      SettingsEntry(id: "connections", title: "Machines", pane: "connections", section: "Machines", terms: "connect pair server environment add remove"),
      SettingsEntry(id: "notifications", title: "Notifications", pane: "notifications", section: "Notifications", terms: "alerts sound badge"),
    ]
    app.settings.append(SettingsPane("notifications", title: "Notifications", symbol: "bell", order: 7) { NoticesPane() })
    app.commands += Self.app + file + edit + view + thread + go
    app.panels[.thread] = { panel in AnyView(SidePanel(threadId: panel.value)) }
    app.panels[.subagents] = { _ in AnyView(SubagentsView()) }
    app.detailRows += [
      DetailRow("machine", in: .machine, order: 10, item: .environment) { MachineRow(thread: $0) },
      DetailRow("workspace", in: .machine, order: 15, item: .workspace) { WorkspaceRow(thread: $0) },
      DetailRow("editor", in: .machine, order: 20, item: .openIn) { _ in EditorRow() },
      DetailRow("changes", in: .git, order: 40, item: .changes) { ChangesRow(thread: $0) },
      DetailRow("lineage", in: .lineage, order: 10, item: .lineage) { LineageRows(thread: $0).id($0.ref) },
      DetailRow("sideChats", in: .sideChats, order: 10, item: .sideChats) { SideChatRows(thread: $0) },
      DetailRow("tasks", in: .tasks, order: 10, item: .tasks) { TaskRows(thread: $0).id($0.ref) },
    ]
  }

  private static func openLink(_ model: AppModel) -> String? { Extensions.app.openLinks.lazy.compactMap { $0(model) }.first }
  private static let hasThread: (AppModel) -> Bool = { $0.selectedThread != nil }

  private static let app = [
    AppCommand("app.checkForUpdates", "Check for Updates…", symbol: "arrow.down.circle", menu: .app, group: -1) { model in Task { await UpdateCheck.shared.run(model) } }
  ]

  private static let file = [
    AppCommand("chat.new", "New Thread", symbol: "square.and.pencil", menu: .file, shortcut: .init("n"), isAvailable: { !$0.servers.isEmpty }) { $0.askForNewThread() },
    AppCommand("chat.newLocal", title: { model in model.project(model.selectedThread?.projectRef).map { "New Thread in \($0.title)" } ?? "New Thread in This Project" }, symbol: "square.and.pencil", menu: .file, shortcut: .init("n", [.command, .shift]), isAvailable: { !$0.servers.isEmpty }) { $0.newThread() },
    AppCommand("project.add", "Add Project…", symbol: "folder.badge.plus", menu: .file, isAvailable: { $0.localServer != nil }) { $0.isAddingProject = true },
    AppCommand("settings.open", "Settings…", symbol: "gearshape", menu: .app, shortcut: .init(","), isAvailable: { !$0.servers.isEmpty }) { $0.destination = .settings },
    AppCommand("rightPanel.close", "Close Tab", symbol: "xmark", menu: .file, group: 1, shortcut: .init("w"), isAvailable: { $0.showsInspector && $0.panels.selected != nil }) { model in
      if let panel = model.panels.selected, Extensions.app.closesWithin[panel.kind]?(model) != true { model.askToClose(panel) }
    },
    AppCommand("rightPanel.new", "New Tab", symbol: "plus.rectangle.on.rectangle", menu: .file, group: 1, shortcut: .init("t"), isAvailable: { $0.destination != nil }) { model in
      // What there is to open, in the panel itself.
      model.panels.selectedId = nil
      model.showsInspector = true
    },
    AppCommand("view.reopenClosed", "Reopen Closed Tab", symbol: "arrow.uturn.backward", menu: .file, group: 1, shortcut: .init("t", [.command, .shift]), isAvailable: \.canReopenPanel) { $0.reopenPanel() },
  ]

  private static let edit = [
    AppCommand("thread.undo", title: { $0.undoNotice.map { "Undo \($0.name)" } ?? "Undo Last Thread Change" }, symbol: "arrow.uturn.backward", menu: .edit, isAvailable: { $0.undoNotice != nil }) { $0.undo() },
  ]

  private static let view = [
    AppCommand("sidebar.toggle", "Toggle Sidebar", symbol: "sidebar.leading", menu: .view, shortcut: .init("b")) { _ in NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar), to: nil, from: nil) },
    AppCommand("threadPanel.toggle", title: { $0.detailsAreOpen ? "Hide Details" : "Show Details" }, symbol: "list.bullet.rectangle", menu: .view, shortcut: .init("b", [.command, .shift])) { $0.detailsAreOpen.toggle() },
    AppCommand("terminal.toggle", title: { $0.showsTerminal ? "Hide Terminal" : "Show Terminal" }, symbol: "terminal", menu: .view, shortcut: .init("j")) { $0.showsTerminal.toggle() },
    AppCommand("rightPanel.toggle", title: { $0.showsInspector ? "Hide Inspector" : "Show Inspector" }, symbol: "sidebar.right", menu: .view, shortcut: .init("b", [.command, .option])) { $0.showsInspector.toggle() },
    AppCommand("rightPanel.toggleMaximized", title: { $0.panels.isMaximized ? "Restore Inspector Size" : "Maximize Inspector" }, symbol: "arrow.up.left.and.arrow.down.right", menu: .view, shortcut: .init("e", [.command, .option]), isAvailable: \.showsInspector) { $0.panels.isMaximized.toggle() },
    AppCommand("view.biggerText", "Make Text Bigger", symbol: "textformat.size.larger", menu: .view, group: 2, shortcut: .init("+", [.command, .option]), isAvailable: { _ in Choices.shared.textSize < Choices.textSizes.upperBound }) { _ in Choices.shared.textSize += 1 },
    AppCommand("view.smallerText", "Make Text Smaller", symbol: "textformat.size.smaller", menu: .view, group: 2, shortcut: .init("-", [.command, .option]), isAvailable: { _ in Choices.shared.textSize > Choices.textSizes.lowerBound }) { _ in Choices.shared.textSize -= 1 },
    AppCommand("diff.toggle", "Changes", symbol: "plus.forwardslash.minus", menu: .view, group: 1, shortcut: .init("d"), isAvailable: hasThread) { model in
      if model.showsInspector, model.panels.selected?.kind == .changes { model.showsInspector = false } else { model.show(.branchChanges) }
    },
  ]

  private static let thread = [
    AppCommand("editor.openFavorite", title: { $0.server?.editor.map { "Open in \(Editors.name($0))" } ?? "Open in Editor" }, symbol: "arrow.up.forward.app", menu: .thread, shortcut: .init("o"), isAvailable: { $0.folder != nil && $0.server?.editor != nil }) { model in
      if let folder = model.folder, let editor = model.server?.editor { model.open(folder, in: editor) }
    },
    AppCommand("thread.stop", "Stop", symbol: "stop.fill", menu: .thread, shortcut: .init("."), isAvailable: { $0.openThread?.detail.activeRun != nil }) { $0.stop() },
    AppCommand("thread.sideChat", "New Side Chat", symbol: "plus.bubble", menu: .thread, isAvailable: { $0.selectedThread?.isChild == false }) { $0.startSideChat() },
    AppCommand("thread.popout", "Open in New Window", symbol: "macwindow.badge.plus", menu: .thread, isAvailable: hasThread) { model in if let thread = model.selectedThread { ThreadWindow.show(thread.ref, model) } },
    AppCommand("thread.pin", title: { $0.chosenThreads.contains { $0.pinnedAt == nil } ? "Pin" : "Unpin" }, symbol: "pin", menu: .thread, group: 1, shortcut: .init("p", [.command, .shift]), isAvailable: hasThread) { $0.togglePin($0.chosen) },
    AppCommand("thread.settle", title: { $0.chosenThreads.contains { !$0.isSettled } ? "Settle" : "Move Back to Active" }, symbol: "checkmark.circle", menu: .thread, group: 1, shortcut: .init("s", [.command, .shift]), isAvailable: hasThread) { $0.toggleSettled($0.chosen) },
    AppCommand("thread.snooze", "Snooze…", symbol: "clock", menu: .thread, group: 1, isAvailable: hasThread) { $0.snoozing = $0.chosen },
    AppCommand("thread.rename", "Rename…", symbol: "pencil", menu: .thread, group: 2, isAvailable: hasThread) { $0.renaming = $0.selectedThread?.ref },
    AppCommand("thread.regenerateTitle", "Regenerate Title", symbol: "sparkles", menu: .thread, group: 2, isAvailable: { $0.selectedThread?.isRetitling == false }) { $0.regenerateTitle($0.chosen) },
    AppCommand("thread.copyReference", "Copy Link", symbol: "link", menu: .thread, group: 2, shortcut: .init("c", [.command, .shift]),
      isAvailable: { openLink($0) != nil || hasThread($0) }
    ) { model in
      if let link = openLink(model) { model.copy(link) } else { model.copyLink(model.chosen) }
    },
    AppCommand("thread.archive", "Archive", symbol: "archivebox", menu: .thread, group: 3, isAvailable: hasThread) { $0.archive($0.chosen) },
    AppCommand("thread.delete", "Delete…", symbol: "trash", menu: .thread, group: 3, isAvailable: hasThread) { $0.delete($0.chosen) },
  ]

  private static let go = [
    AppCommand("navigation.back", "Back", symbol: "chevron.left", menu: .go, shortcut: .init("["), isAvailable: { $0.canGoBack }) { $0.goBack() },
    AppCommand("navigation.forward", "Forward", symbol: "chevron.right", menu: .go, shortcut: .init("]"), isAvailable: { $0.canGoForward }) { $0.goForward() },
    AppCommand("thread.next", "Next Thread", symbol: "arrow.down", menu: .go, group: 1, shortcut: .init("]", [.command, .shift])) { $0.step(1) },
    AppCommand("thread.previous", "Previous Thread", symbol: "arrow.up", menu: .go, group: 1, shortcut: .init("[", [.command, .shift])) { $0.step(-1) },
    AppCommand("thread.previousTurn", "Previous Message of Yours", symbol: "arrow.up.message", menu: .go, group: 1, isAvailable: { $0.openThread != nil }) { _ in ThreadMap.front?.step(-1) },
    AppCommand("thread.nextTurn", "Next Message of Yours", symbol: "arrow.down.message", menu: .go, group: 1, isAvailable: { $0.openThread != nil }) { _ in ThreadMap.front?.step(1) },
    AppCommand("usage.open", "Usage", symbol: Page.usage.symbol, menu: .go, group: 2, shortcut: .init("u")) { model in
      // As in T3, the same shortcut leads back to where the person was.
      model.toggle(page: .page(.usage))
    },
  ] + (1...9).map { number in
    AppCommand("thread.jump.\(number)", "Thread \(number)", shortcut: .init("\(number)")) { $0.jump(to: number) }
  }
}
