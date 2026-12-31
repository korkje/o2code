import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The commands, settings and details that belong to the window itself.
enum BuiltIn: FeatureModule {
  static func add(to app: inout Extensions) {
    app.settings.append(SettingsPane("connections", title: "Machines", symbol: "desktopcomputer", order: 10) { MachinesPane() })
    app.commands += file + view + thread
    app.detailRows += [
      DetailRow("machine", in: .machine, order: 10) { _ in MachineRow() },
      DetailRow("editor", in: .machine, order: 20) { _ in EditorRow() },
      DetailRow("branch", in: .git, order: 10) { BranchRow(thread: $0) },
      DetailRow("changes", in: .git, order: 30) { _ in ChangesRow() },
    ]
  }

  private static let hasThread: (AppModel) -> Bool = { $0.selectedThread != nil }

  private static let file = [
    AppCommand("chat.new", "New Thread", symbol: "square.and.pencil", menu: .file, shortcut: .init("n"), isAvailable: { !$0.servers.isEmpty }) { $0.newThread() },
    AppCommand("settings.open", "Settings…", symbol: "gearshape", menu: .app, shortcut: .init(","), isAvailable: { !$0.servers.isEmpty }) { $0.destination = .settings },
  ]

  private static let view = [
    AppCommand("threadPanel.toggle", title: { $0.showsDetails ? "Hide Details" : "Show Details" }, symbol: "list.bullet.rectangle", menu: .view, shortcut: .init("b", [.command, .shift])) { $0.showsDetails.toggle() },
    AppCommand("terminal.toggle", title: { $0.showsTerminal ? "Hide Terminal" : "Show Terminal" }, symbol: "terminal", menu: .view, shortcut: .init("j")) { $0.showsTerminal.toggle() },
    AppCommand("rightPanel.toggle", title: { $0.showsInspector ? "Hide Inspector" : "Show Inspector" }, symbol: "sidebar.right", menu: .view, shortcut: .init("b", [.command, .option])) { $0.showsInspector.toggle() },
  ]

  private static let thread = [
    AppCommand("thread.stop", "Stop", symbol: "stop.fill", menu: .thread, shortcut: .init("."), isAvailable: { $0.openThread?.detail.activeRun != nil }) { $0.stop() },
    AppCommand("thread.pin", title: { $0.selectedThread?.pinnedAt == nil ? "Pin" : "Unpin" }, symbol: "pin", menu: .thread, group: 1, shortcut: .init("p", [.command, .shift]), isAvailable: hasThread) { $0.togglePin() },
    AppCommand("thread.settle", title: { $0.selectedThread?.isSettled == true ? "Move Back to Active" : "Settle" }, symbol: "checkmark.circle", menu: .thread, group: 1, shortcut: .init("s", [.command, .shift]), isAvailable: hasThread) { $0.toggleSettled() },
    AppCommand("thread.next", "Next Thread", symbol: "arrow.down", menu: .thread, group: 2, shortcut: .init("]", [.command, .shift])) { $0.step(1) },
    AppCommand("thread.previous", "Previous Thread", symbol: "arrow.up", menu: .thread, group: 2, shortcut: .init("[", [.command, .shift])) { $0.step(-1) },
  ]
}
