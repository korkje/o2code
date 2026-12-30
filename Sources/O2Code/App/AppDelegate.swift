import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
  private let studio = Studio.fromEnvironment()
  private lazy var model = AppModel(store: studio?.store ?? .standard)
  private var window: NSWindow!

  func applicationWillFinishLaunching(_ notification: Notification) {
    // Under test the app has no Dock icon and never comes to the front.
    NSApp.setActivationPolicy(studio == nil ? .regular : .accessory)
    NSApp.mainMenu = MainMenu.make(target: self)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let host = NSHostingController(rootView: RootView().environment(model))
    host.sceneBridgingOptions = [.toolbars, .title]
    host.sizingOptions = .minSize

    window = studio == nil ? NSWindow() : OffscreenWindow()
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.contentViewController = host
    window.toolbarStyle = .unified
    window.collectionBehavior = .fullScreenPrimary
    window.isReleasedWhenClosed = false
    window.title = "o2code"
    window.setContentSize(NSSize(width: 1280, height: 820))
    model.start()

    if let studio {
      studio.run(window: window, model: model)
    } else {
      if !window.setFrameUsingName("main") { window.center() }
      window.setFrameAutosaveName("main")
      window.makeKeyAndOrderFront(nil)
    }
  }

  func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if !hasVisibleWindows { window.makeKeyAndOrderFront(nil) }
    return true
  }

  func applicationDidBecomeActive(_ notification: Notification) { model.visitOpenThread() }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  // MARK: Menu actions

  @objc func newThread() { model.newThread() }
  @objc func stopTurn() { model.stop() }
  @objc func toggleDetails() { model.showsDetails.toggle() }
  @objc func toggleTerminal() { model.showsTerminal.toggle() }
  @objc func toggleInspector() { model.showsInspector.toggle() }
  @objc func showSettings() { model.destination = .notBuilt(.settings) }
  @objc func togglePin() { model.togglePin() }
  @objc func toggleSettled() { model.toggleSettled() }
  @objc func nextThread() { model.step(1) }
  @objc func previousThread() { model.step(-1) }
  @objc func unpair() { model.unpair() }
}

extension AppDelegate: NSMenuItemValidation {
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    let thread = model.selectedThread
    switch item.action {
    case #selector(newThread): return model.status != .unpaired
    case #selector(stopTurn): return model.openThread?.detail.activeRun != nil
    case #selector(togglePin):
      item.title = thread?.pinnedAt == nil ? "Pin" : "Unpin"
      return thread != nil
    case #selector(toggleSettled):
      item.title = thread?.isSettled == true ? "Move Back to Active" : "Settle"
      return thread != nil
    case #selector(toggleDetails): item.title = model.showsDetails ? "Hide Details" : "Show Details"
    case #selector(toggleTerminal): item.title = model.showsTerminal ? "Hide Terminal" : "Show Terminal"
    case #selector(toggleInspector): item.title = model.showsInspector ? "Hide Inspector" : "Show Inspector"
    case #selector(unpair): return model.status != .unpaired
    default: break
    }
    return true
  }
}

private enum MainMenu {
  static func make(target: AppDelegate) -> NSMenu {
    func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, own: Bool = false) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = modifiers
      if own { item.target = target }
      return item
    }
    func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
      let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      parent.submenu = NSMenu(title: title)
      parent.submenu?.items = items
      return parent
    }
    let line = NSMenuItem.separator
    let services = menu("Services", [])
    let window = menu("Window", [
      item("Minimize", #selector(NSWindow.performMiniaturize), "m"),
      item("Zoom", #selector(NSWindow.performZoom)),
      line(),
      item("Bring All to Front", #selector(NSApplication.arrangeInFront)),
    ])
    let main = NSMenu()
    main.items = [
      menu("o2code", [
        item("About o2code", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
        line(),
        item("Settings…", #selector(AppDelegate.showSettings), ",", own: true),
        item("Disconnect from Server…", #selector(AppDelegate.unpair), own: true),
        line(),
        services,
        line(),
        item("Hide o2code", #selector(NSApplication.hide), "h"),
        item("Hide Others", #selector(NSApplication.hideOtherApplications), "h", [.command, .option]),
        item("Show All", #selector(NSApplication.unhideAllApplications)),
        line(),
        item("Quit o2code", #selector(NSApplication.terminate), "q"),
      ]),
      menu("File", [
        item("New Thread", #selector(AppDelegate.newThread), "n", own: true),
        line(),
        item("Close Window", #selector(NSWindow.performClose), "w"),
      ]),
      menu("Edit", [
        item("Undo", Selector(("undo:")), "z"),
        item("Redo", Selector(("redo:")), "z", [.command, .shift]),
        line(),
        item("Cut", #selector(NSText.cut), "x"),
        item("Copy", #selector(NSText.copy(_:)), "c"),
        item("Paste", #selector(NSText.paste), "v"),
        item("Select All", #selector(NSText.selectAll), "a"),
        line(),
        find("Find…", .showFindInterface, "f"),
        find("Find Next", .nextMatch, "g"),
        find("Find Previous", .previousMatch, "g", [.command, .shift]),
      ]),
      menu("View", [
        item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar), "s", [.command, .control]),
        item("Hide Details", #selector(AppDelegate.toggleDetails), "d", [.command, .option], own: true),
        item("Show Terminal", #selector(AppDelegate.toggleTerminal), "j", own: true),
        item("Show Inspector", #selector(AppDelegate.toggleInspector), "i", [.command, .option], own: true),
        line(),
        item("Enter Full Screen", #selector(NSWindow.toggleFullScreen), "f", [.command, .control]),
      ]),
      menu("Thread", [
        item("Stop", #selector(AppDelegate.stopTurn), ".", own: true),
        line(),
        item("Pin", #selector(AppDelegate.togglePin), "p", [.command, .option], own: true),
        item("Settle", #selector(AppDelegate.toggleSettled), "e", own: true),
        line(),
        item("Next Thread", #selector(AppDelegate.nextThread), "]", [.command, .shift], own: true),
        item("Previous Thread", #selector(AppDelegate.previousThread), "[", [.command, .shift], own: true),
      ]),
      window,
    ]
    NSApp.servicesMenu = services.submenu
    NSApp.windowsMenu = window.submenu
    return main
  }

  private static func find(_ title: String, _ action: NSTextFinder.Action, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: #selector(NSTextView.performTextFinderAction), keyEquivalent: key)
    item.keyEquivalentModifierMask = modifiers
    item.tag = action.rawValue
    return item
  }
}
