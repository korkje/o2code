import AppKit
import O2Core
import SwiftUI

/// One thread in a window of its own, to keep an eye on beside the main window.
final class ThreadWindow: NSObject, NSWindowDelegate {
  private static var open: [Ref: ThreadWindow] = [:]
  /// Commands act on what the main window shows, so they rest while one of these has the keyboard.
  static var hasKeyboard: Bool { NSApp.keyWindow.map(isOne) ?? false }
  static func isOne(_ window: NSWindow) -> Bool { window.delegate is ThreadWindow }

  let window: NSWindow
  private let ref: Ref

  static func show(_ ref: Ref, _ model: AppModel) {
    let shown = open[ref] ?? ThreadWindow(ref, model)
    open[ref] = shown
    shown.window.makeKeyAndOrderFront(nil)
  }

  private init(_ ref: Ref, _ model: AppModel) {
    self.ref = ref
    window = AppModel.isStudio && !Studio.isSeen ? OffscreenWindow() : NSWindow()
    super.init()
    let host = NSHostingController(rootView: ThreadWindowView(ref: ref).environment(model))
    host.sceneBridgingOptions = [.toolbars, .title]
    host.sizingOptions = .minSize
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.contentViewController = host
    window.toolbarStyle = .unified
    window.isReleasedWhenClosed = false
    window.collectionBehavior = AppModel.isStudio && !Studio.isSeen ? [.transient, .ignoresCycle, .fullScreenNone] : .fullScreenPrimary
    window.setContentSize(NSSize(width: 560, height: 720))
    window.delegate = self
    // Beside the ones that are open already, not on top of them.
    if let last = Self.open.values.first?.window ?? NSApp.mainWindow {
      window.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 40, y: last.frame.maxY - 40))
    } else {
      window.center()
    }
  }

  static func close(_ ref: Ref) { open[ref]?.window.close() }

  func windowWillClose(_ notification: Notification) {
    // Lets go of the thread's stream as well.
    window.contentViewController = nil
    Self.open[ref] = nil
  }
}

private struct ThreadWindowView: View {
  @Environment(AppModel.self) private var model
  let ref: Ref

  var body: some View {
    let thread = model.server(ref.server)?.shell.threads[ref.id]
    SideThreadView(ref: ref, isAlone: true)
      .frame(minWidth: 380, minHeight: 320)
      .navigationTitle(thread?.title ?? "Thread")
      .navigationSubtitle(model.project(thread?.projectRef)?.title ?? "")
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button("Back to the Main Window", systemImage: "macwindow.on.rectangle") {
            model.destination = .thread(ref)
            ThreadWindow.close(ref)
          }
          .help("Show in the main window")
        }
      }
  }
}
