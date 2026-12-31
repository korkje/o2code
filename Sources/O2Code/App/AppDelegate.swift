import AppKit
import O2Core
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
  private let studio = Studio.fromEnvironment()
  private lazy var model = AppModel(store: studio?.store ?? .standard)
  private lazy var menu = MainMenu(model: model)
  private var window: NSWindow!

  func applicationWillFinishLaunching(_ notification: Notification) {
    // Under test the app has no Dock icon and never comes to the front.
    NSApp.setActivationPolicy(studio == nil ? .regular : .accessory)
    Features.start()
    NSApp.mainMenu = menu.make()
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
}
