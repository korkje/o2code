import AppKit
import O2Core

/// The menu bar: the usual Mac items, with the app's commands in their places.
final class MainMenu: NSObject, NSMenuItemValidation {
  private let model: AppModel
  private var commands: [String: AppCommand] = [:]

  init(model: AppModel) { self.model = model }

  @objc private func run(_ item: NSMenuItem) { command(of: item)?.run(model) }

  private func command(of item: NSMenuItem) -> AppCommand? { (item.representedObject as? String).flatMap { commands[$0] } }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    guard let command = command(of: item) else { return true }
    item.title = command.title(model)
    return command.isAvailable(model)
  }

  func make() -> NSMenu {
    commands = Dictionary(Extensions.app.commands.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    let services = menu("Services", [])
    let window = menu("Window", [
      item("Minimize", #selector(NSWindow.performMiniaturize), "m"),
      item("Zoom", #selector(NSWindow.performZoom)),
      .separator(),
      item("Bring All to Front", #selector(NSApplication.arrangeInFront)),
    ])
    let main = NSMenu()
    main.items = [
      menu("o2code", [
        item("About o2code", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
        .separator(),
      ] + own(.app) + [
        .separator(),
        services,
        .separator(),
        item("Hide o2code", #selector(NSApplication.hide), "h"),
        item("Hide Others", #selector(NSApplication.hideOtherApplications), "h", [.command, .option]),
        item("Show All", #selector(NSApplication.unhideAllApplications)),
        .separator(),
        item("Quit o2code", #selector(NSApplication.terminate), "q"),
      ]),
      menu("File", own(.file) + [.separator(), item("Close Window", #selector(NSWindow.performClose), "w")]),
      menu("Edit", [
        item("Undo", Selector(("undo:")), "z"),
        item("Redo", Selector(("redo:")), "z", [.command, .shift]),
        .separator(),
        item("Cut", #selector(NSText.cut), "x"),
        item("Copy", #selector(NSText.copy(_:)), "c"),
        item("Paste", #selector(NSText.paste), "v"),
        item("Select All", #selector(NSText.selectAll), "a"),
        .separator(),
        find("Find…", .showFindInterface, "f"),
        find("Find Next", .nextMatch, "g"),
        find("Find Previous", .previousMatch, "g", [.command, .shift]),
      ] + separated(own(.edit))),
      menu("View", [item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar), "b")] + own(.view) + [
        .separator(),
        item("Enter Full Screen", #selector(NSWindow.toggleFullScreen), "f", [.command, .control]),
      ]),
      menu("Thread", own(.thread)),
    ]
    // Shortcuts work only for what is in a menu, so commands without a place there are in it unseen.
    let unseen = Extensions.app.commands.filter { $0.menu == nil && $0.shortcut != nil }.map(item)
    for item in unseen { (item.isHidden, item.allowsKeyEquivalentWhenHidden) = (true, true) }
    let go = own(.go) + unseen
    if !go.isEmpty { main.addItem(menu("Go", go)) }
    main.addItem(window)
    NSApp.servicesMenu = services.submenu
    NSApp.windowsMenu = window.submenu
    return main
  }

  /// The app's commands for one menu, with a line between groups.
  private func own(_ place: AppCommand.Menu) -> [NSMenuItem] {
    let groups = Dictionary(grouping: Extensions.app.commands.filter { $0.menu == place }, by: \.group).sorted { $0.key < $1.key }
    return Array(groups.map { $0.value.map(item) }.joined(separator: [.separator()]))
  }

  private func separated(_ items: [NSMenuItem]) -> [NSMenuItem] { items.isEmpty ? [] : [.separator()] + items }

  private func item(_ command: AppCommand) -> NSMenuItem {
    let item = item(command.title(model), #selector(run), command.shortcut?.key ?? "", command.shortcut?.modifiers ?? .command)
    item.target = self
    item.representedObject = command.id
    if let symbol = command.symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    return item
  }

  private func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
    item.keyEquivalentModifierMask = modifiers
    return item
  }

  private func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
    let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    parent.submenu = NSMenu(title: title)
    parent.submenu?.items = items
    return parent
  }

  private func find(_ title: String, _ action: NSTextFinder.Action, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
    let item = item(title, #selector(NSTextView.performTextFinderAction), key, modifiers)
    item.tag = action.rawValue
    return item
  }
}
