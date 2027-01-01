import AppKit
import O2Core
import T3Kit

/// The menu bar: the usual Mac items, with the app's commands in their places.
final class MainMenu: NSObject, NSMenuItemValidation {
  private let model: AppModel
  private var commands: [String: AppCommand] = [:]

  private(set) var bar = NSMenu()

  init(model: AppModel) { self.model = model }

  @objc private func run(_ item: NSMenuItem) { command(of: item)?.run(model) }

  private func command(of item: NSMenuItem) -> AppCommand? { (item.representedObject as? String).flatMap { commands[$0] } }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(find(_:)) { return Self.searchable != nil || ThreadFind.front != nil || model.destination == .settings }
    guard let command = command(of: item) else { return true }
    item.title = command.title(model)
    if ThreadWindow.hasKeyboard, command.menu != .app { return false }
    return command.isAvailable(model)
  }

  /// Shows the shortcuts set in T3 Code, now and whenever they change.
  func followShortcuts() {
    withObservationTracking {
      show(KeyRouter.rules(model))
    } onChange: { [weak self] in
      Task { @MainActor in self?.followShortcuts() }
    }
  }

  private func show(_ rules: KeyRules) {
    var shortcuts: [String: AppCommand.Shortcut] = [:]
    for command in Extensions.app.commands {
      // Several can do the same; the menu keeps the usual one. Keys alone, such as Escape, would
      // act while something is written, so only the router has those.
      let set = rules.keys(for: command.id).compactMap(\.menuKey).map { AppCommand.Shortcut($0.key, $0.modifiers) }
      if let shown = set.first(where: { $0 == command.shortcut }) ?? set.first(where: { !$0.modifiers.isDisjoint(with: [.command, .control]) }) {
        shortcuts[command.id] = shown
      } else if !set.isEmpty || rules.isEmpty || !Self.setInT3.contains(command.id) {
        // A command T3 has keys for but no rule was cleared by the person.
        shortcuts[command.id] = command.shortcut
      }
    }
    func visit(_ menu: NSMenu) {
      for item in menu.items {
        if let submenu = item.submenu { visit(submenu) }
        guard let command = command(of: item) else { continue }
        (item.keyEquivalent, item.keyEquivalentModifierMask) = shortcuts[command.id].map { ($0.key, $0.modifiers) } ?? ("", [])
      }
    }
    visit(bar)
    model.shortcuts = shortcuts
  }

  /// The commands that have a shortcut in T3 Code out of the box.
  private static let setInT3: Set<String> = Set("""
    appearance.cycle chat.find chat.new chat.newLocal chat.newWithoutProject commandPalette.toggle
    composer.branch composer.decreaseEffort composer.dictation composer.effort composer.host composer.increaseEffort
    composer.mode composer.previousWorktree composer.sendAlternate composer.sendAndNewThread composer.sendAndNextThread composer.sendBackground
    composer.stash composer.workspace diff.toggle editor.openFavorite filePicker.toggle modelPicker.nextProvider
    modelPicker.previousProvider modelPicker.toggle navigation.back navigation.forward preview.find preview.focusUrl
    preview.refresh preview.resetZoom preview.toggle preview.zoomIn preview.zoomOut projectSearch.toggle
    pullRequest.copyNumber rightPanel.close rightPanel.new rightPanel.toggle rightPanel.toggleMaximized sidebar.toggle
    terminal.close terminal.new terminal.next terminal.previous terminal.split terminal.splitVertical
    terminal.toggle theme.select themeEditor.toggle thread.copyReference thread.editQueuedMessage thread.next
    thread.pin thread.previous thread.settle thread.steerQueuedMessage thread.stop thread.undo
    threadPanel.toggle usage.cost usage.limits usage.open usage.period.day usage.period.month
    usage.period.quarter usage.period.week usage.tokens view.reopenClosed workspace.focusNext workspace.focusPrevious
    """.split(whereSeparator: \.isWhitespace).map(String.init) + (1...9).map { "thread.jump.\($0)" })

  func make() {
    commands = Dictionary(Extensions.app.commands.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    let services = menu("Services", [])
    let window = menu("Window", [
      item("Minimize", #selector(NSWindow.performMiniaturize), "m"),
      item("Zoom", #selector(NSWindow.performZoom)),
      .separator(),
      item("Bring All to Front", #selector(NSApplication.arrangeInFront)),
    ])
    let main = NSMenu(title: "Main")
    main.items = [
      menu("O2 Code", [
        item("About O2 Code", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
        .separator(),
      ] + own(.app) + [
        .separator(),
        services,
        .separator(),
        item("Hide O2 Code", #selector(NSApplication.hide), "h"),
        item("Hide Others", #selector(NSApplication.hideOtherApplications), "h", [.command, .option]),
        item("Show All", #selector(NSApplication.unhideAllApplications)),
        .separator(),
        item("Quit O2 Code", #selector(NSApplication.terminate), "q"),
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
      menu("View", own(.view) + [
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
    bar = main
  }

  /// The app's commands for one menu, with a line between groups.
  private func own(_ place: AppCommand.Menu) -> [NSMenuItem] {
    let groups = Dictionary(grouping: Extensions.app.commands.filter { $0.menu == place }, by: \.group).sorted { $0.key < $1.key }
    // Every line has to be an item of its own: AppKit refuses one that is in a menu already.
    return Array(groups.enumerated().map { ($0.offset == 0 ? [] : [.separator()]) + $0.element.value.map(item) }.joined())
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

  /// Searches the text the keyboard is in when that has a search of its own, else the open thread.
  @objc private func find(_ item: NSMenuItem) {
    if let text = Self.searchable { return text.performTextFinderAction(item) }
    if model.destination == .settings { return model.settingsSearchRequest += 1 }
    switch NSTextFinder.Action(rawValue: item.tag) {
    case .nextMatch: ThreadFind.front?.step(1)
    case .previousMatch: ThreadFind.front?.step(-1)
    default: ThreadFind.front?.show()
    }
  }

  private static var searchable: NSTextView? {
    guard let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.usesFindBar || text.usesFindPanel else { return nil }
    return text
  }

  private func find(_ title: String, _ action: NSTextFinder.Action, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
    let item = item(title, #selector(find(_:)), key, modifiers)
    item.target = self
    item.tag = action.rawValue
    return item
  }
}
