import AppKit
import O2Core
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
  private let studio = Studio.fromEnvironment()
  private lazy var model = AppModel(store: studio?.store ?? .standard)
  private lazy var menu = MainMenu(model: model)
  private var window: NSWindow!
  private lazy var router = KeyRouter(model: model, window: window)

  func applicationWillFinishLaunching(_ notification: Notification) {
    if studio != nil {
      if !Studio.isSeen { Unseen.start() }
      // AppKit catches exceptions and goes on with things half done. A test run should end instead.
      UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
    }
    // Under test the app has no Dock icon and never comes to the front.
    NSApp.setActivationPolicy(studio == nil || Studio.isSeen ? .regular : .accessory)
    Features.start()
    menu.make()
    NSApp.mainMenu = menu.bar
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let host = NSHostingController(rootView: RootView().environment(model))
    host.sceneBridgingOptions = [.toolbars, .title]
    host.sizingOptions = .minSize

    if studio != nil, !Studio.isSeen { SideWindow.make = { OffscreenWindow() } }
    window = studio == nil || Studio.isSeen ? NSWindow() : OffscreenWindow()
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.contentViewController = host
    window.toolbarStyle = .unified
    // Mission Control would bring a test window into view, so it leaves that kind out.
    window.collectionBehavior = studio == nil || Studio.isSeen ? .fullScreenPrimary : [.transient, .ignoresCycle, .fullScreenNone]
    window.isReleasedWhenClosed = false
    window.title = "O2 Code"
    window.setContentSize(NSSize(width: 1280, height: 820))
    Notices.shared.start(model)
    AppUpdate.shared.start()
    model.start()
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [model, router] event in Self.undoes(event, model) || Self.searches(event, model) || router.handles(event) ? nil : event }
    NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [model] event in Self.showNumbers(event.modifierFlags, model); return event }
    NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { Self.leaveField($0); return $0 }
    menu.followShortcuts()

    if let studio {
      studio.run(window: window, model: model)
    } else {
      if !window.setFrameUsingName("main") { window.center() }
      window.setFrameAutosaveName("main")
      window.makeKeyAndOrderFront(nil)
    }
  }

  /// A click elsewhere ends searching and renaming. AppKit only moves the keyboard when what was
  /// clicked wants it, and most of the window doesn't.
  static func leaveField(_ click: NSEvent) {
    guard let window = click.window, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
      let field = editor.delegate as? NSView, field is NSSearchField || field is TitleField.Field,
      !field.convert(field.bounds, to: nil).contains(click.locationInWindow)
    else { return }
    window.makeFirstResponder(nil)
  }

  /// The arrow keys go through what the sidebar found while the keyboard stays in its search field.
  static func searches(_ event: NSEvent, _ model: AppModel) -> Bool {
    guard model.isSearchFocused, !model.search.isEmpty, event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
      (event.window?.firstResponder as? NSTextView)?.hasMarkedText() == false else { return false }
    let found = model.found
    guard !found.isEmpty else { return false }
    switch event.keyCode {
    case 125: model.foundIndex = model.foundIndex.map { ($0 + 1) % found.count } ?? 0
    case 126: model.foundIndex = ((model.foundIndex ?? 0) + found.count - 1) % found.count
    case 36, 76: model.open(found[min(model.foundIndex ?? 0, found.count - 1)])
    default: return false
    }
    return true
  }

  private static var numbering: Task<Void, Never>?
  /// Holding ⌘ alone for a moment shows which number opens which thread. A quick shortcut never does.
  static func showNumbers(_ flags: NSEvent.ModifierFlags, _ model: AppModel) {
    numbering?.cancel()
    guard flags.intersection([.command, .shift, .option, .control]) == .command else {
      if model.showsNumbers { model.showsNumbers = false }
      return
    }
    numbering = Task {
      try? await Task.sleep(for: .milliseconds(300))
      if !Task.isCancelled { model.showsNumbers = true }
    }
  }

  func applicationDidResignActive(_ notification: Notification) { Self.showNumbers([], model) }

  /// ⌘Z takes back what just happened to a thread, until something is typed. After that it belongs to the text.
  static func undoes(_ event: NSEvent, _ model: AppModel) -> Bool {
    guard model.undoNotice?.ownsShortcut == true else { return false }
    let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
    if modifiers == .command, event.charactersIgnoringModifiers == "z" {
      model.undo()
      return true
    }
    if !modifiers.contains(.command) { model.undoNotice?.ownsShortcut = false }
    return false
  }

  func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
    if !hasVisibleWindows { window.makeKeyAndOrderFront(nil) }
    return true
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    model.visitOpenThread()
    Notices.shared.appBecameActive()
  }

  func applicationWillTerminate(_ notification: Notification) { AppUpdate.shared.finish() }

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
}
