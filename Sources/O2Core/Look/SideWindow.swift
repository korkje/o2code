import AppKit
import SwiftUI

/// A window beside the main one, for a thread or a web page to keep an eye on.
package final class SideWindow: NSObject, NSWindowDelegate {
  /// How a window is made. A test run keeps its own where no screen shows them.
  package static var make: () -> NSWindow = { NSWindow() }
  private static var open: [String: SideWindow] = [:]

  /// Commands act on what the main window shows, so they rest while one of these has the keyboard.
  package static var hasKeyboard: Bool { NSApp.keyWindow.map(isOne) ?? false }
  package static func isOne(_ window: NSWindow) -> Bool { window.delegate is SideWindow }

  private let id: String
  private let window: NSWindow
  private let closed: () -> Void

  /// Shows the window with this name, and makes it first if there is none.
  package static func show(_ id: String, size: NSSize, closed: @escaping () -> Void = {}, @ViewBuilder content: () -> some View) {
    let shown = open[id] ?? SideWindow(id, size: size, closed: closed, content: AnyView(content()))
    open[id] = shown
    shown.window.makeKeyAndOrderFront(nil)
  }

  package static func close(_ id: String) { open[id]?.window.close() }

  /// Above the windows of all apps, and over one that fills the screen.
  package static func keepOnTop(_ id: String, _ stays: Bool) {
    guard let window = open[id]?.window, !AppModel.isStudio else { return }
    window.level = stays ? .floating : .normal
    window.collectionBehavior = stays ? [.canJoinAllSpaces, .fullScreenAuxiliary] : .fullScreenPrimary
  }

  private init(_ id: String, size: NSSize, closed: @escaping () -> Void, content: AnyView) {
    (self.id, self.closed) = (id, closed)
    window = Self.make()
    super.init()
    let host = NSHostingController(rootView: content)
    host.sceneBridgingOptions = [.toolbars, .title]
    host.sizingOptions = .minSize
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.contentViewController = host
    window.toolbarStyle = .unified
    window.isReleasedWhenClosed = false
    window.collectionBehavior = AppModel.isStudio ? [.transient, .ignoresCycle, .fullScreenNone] : .fullScreenPrimary
    window.setContentSize(size)
    window.delegate = self
    // Beside the ones that are open already, not on top of them.
    if let last = Self.open.values.first?.window ?? NSApp.mainWindow {
      window.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 40, y: last.frame.maxY - 40))
    } else {
      window.center()
    }
  }

  package func windowWillClose(_ notification: Notification) {
    // Lets go of what it showed as well.
    window.contentViewController = nil
    Self.open[id] = nil
    closed()
  }
}
