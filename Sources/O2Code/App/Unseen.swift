import AppKit
import ObjectiveC

/// Keeps a test run out of sight. The one window it shows stays beyond every screen. Sheets,
/// alerts, popovers and menus are windows of their own that AppKit puts on a real screen, pulling
/// the main window along, so in a test they are never opened: they are kept here for pictures.
@MainActor enum Unseen {
  /// What a person would see on top now, such as a sheet or a popover, last opened last.
  private(set) static var kept: [NSObject] = []

  static func start() {
    // What a test copies is not for the person who sits at the Mac.
    let board = NSPasteboard.withUniqueName()
    let general: @convention(block) (AnyObject) -> NSPasteboard = { _ in board }
    replace(#selector(getter: NSPasteboard.general), in: object_getClass(NSPasteboard.self)!) { _ in general }
    // Whatever else happens, no window but the main one can be seen or come up.
    replace(#selector(setter: NSWindow.alphaValue)) { original in
      let call = unsafeBitCast(original, to: (@convention(c) (NSWindow, Selector, CGFloat) -> Void).self)
      let block: @convention(block) (NSWindow, CGFloat) -> Void = { call($0, #selector(setter: NSWindow.alphaValue), $0 is OffscreenWindow ? $1 : 0) }
      return block
    }
    replace(#selector(NSWindow.order(_:relativeTo:))) { original in
      let call = unsafeBitCast(original, to: (@convention(c) (NSWindow, Selector, Int, Int) -> Void).self)
      let block: @convention(block) (NSWindow, Int, Int) -> Void = { window, place, other in
        if place == 0 || window is OffscreenWindow { call(window, #selector(NSWindow.order(_:relativeTo:)), place, other) }
      }
      return block
    }
    for selector in [#selector(NSWindow.makeKeyAndOrderFront), #selector(NSWindow.orderFront), #selector(NSWindow.orderBack)] {
      replace(selector) { original in
        let call = unsafeBitCast(original, to: (@convention(c) (NSWindow, Selector, AnyObject?) -> Void).self)
        let block: @convention(block) (NSWindow, AnyObject?) -> Void = { if $0 is OffscreenWindow { call($0, selector, $1) } }
        return block
      }
    }
    let regardless: @convention(block) (NSWindow) -> Void = { _ in }
    replace(#selector(NSWindow.orderFrontRegardless)) { _ in regardless }
    let child: @convention(block) (NSWindow, NSWindow, Int) -> Void = { _, _, _ in }
    replace(#selector(NSWindow.addChildWindow(_:ordered:))) { _ in child }
    // On every window, since a dialog can open over a sheet too.
    let begin: @convention(block) (NSWindow, NSWindow, ((Int) -> Void)?) -> Void = { open($1, over: $0, done: $2) }
    for selector in [#selector(NSWindow.beginSheet(_:completionHandler:)), #selector(NSWindow.beginCriticalSheet(_:completionHandler:))] {
      replace(selector) { _ in begin }
    }
    let end: @convention(block) (NSWindow, NSWindow) -> Void = { close($1, NSApplication.ModalResponse.stop.rawValue) }
    replace(#selector(NSWindow.endSheet(_:) as (NSWindow) -> (NSWindow) -> Void)) { _ in end }
    let answer: @convention(block) (NSWindow, NSWindow, Int) -> Void = { close($1, $2) }
    replace(#selector(NSWindow.endSheet(_:returnCode:))) { _ in answer }
    let modal: @convention(block) (NSApplication, NSWindow) -> Int = { _, _ in
      print("A dialog was asked for that would have blocked the run.")
      return NSApplication.ModalResponse.cancel.rawValue
    }
    replace(#selector(NSApplication.runModal(for:)), in: NSApplication.self) { _ in modal }

    let show: @convention(block) (NSPopover, NSRect, NSView, UInt) -> Void = { popover, _, view, _ in
      popover.appearance = view.effectiveAppearance
      kept.removeAll { $0 === popover }
      kept.append(popover)
    }
    replace(#selector(NSPopover.show(relativeTo:of:preferredEdge:)), in: NSPopover.self) { _ in show }
    let isShown: @convention(block) (NSPopover) -> Bool = { popover in kept.contains { $0 === popover } }
    replace(#selector(getter: NSPopover.isShown), in: NSPopover.self) { _ in isShown }
    for selector in [#selector(NSPopover.close), #selector(NSPopover.performClose)] {
      let close: @convention(block) (NSPopover) -> Void = { popover in
        guard kept.contains(where: { $0 === popover }) else { return }
        kept.removeAll { $0 === popover }
        let note = Notification(name: NSPopover.didCloseNotification, object: popover)
        popover.delegate?.popoverDidClose?(note)
        NotificationCenter.default.post(note)
      }
      replace(selector, in: NSPopover.self) { _ in close }
    }
    let menu: @convention(block) (NSMenu, NSMenuItem?, NSPoint, NSView?) -> Bool = { menu, _, _, _ in
      print("menu:", menu.items.map { $0.isSeparatorItem ? "-" : $0.title }.joined(separator: " | "))
      return false
    }
    replace(#selector(NSMenu.popUp(positioning:at:in:)), in: NSMenu.self) { _ in menu }
    let contextMenu: @convention(block) (AnyObject, NSMenu, NSEvent, NSView) -> Void = { _, menu, _, _ in
      menu.delegate?.menuNeedsUpdate?(menu)
      print("menu:", menu.items.map { $0.isSeparatorItem ? "-" : $0.title }.joined(separator: " | "))
    }
    replace(#selector(NSMenu.popUpContextMenu(_:with:for:)), in: object_getClass(NSMenu.self)!) { _ in contextMenu }
    watch()
  }

  /// The windows that pictured popovers live in, kept since a view that loses its window starts over.
  private static var hosts: [NSWindow] = []
  private static var answers: [ObjectIdentifier: (Int) -> Void] = [:]

  private static func open(_ sheet: NSWindow, over parent: NSWindow, done: ((Int) -> Void)?) {
    // A dialog over this sheet must end up here too, and not in a method of the sheet's own.
    for selector in [#selector(NSWindow.beginSheet(_:completionHandler:)), #selector(NSWindow.beginCriticalSheet(_:completionHandler:))]
    where class_getMethodImplementation(type(of: sheet), selector) != class_getMethodImplementation(NSWindow.self, selector) {
      print("\(type(of: sheet)) opens sheets its own way, so the run stops here.")
      exit(1)
    }
    kept.append(sheet)
    sheet.appearance = parent.effectiveAppearance
    answers[ObjectIdentifier(sheet)] = done
  }

  private static func close(_ sheet: NSWindow, _ response: Int) {
    kept.removeAll { $0 === sheet }
    answers.removeValue(forKey: ObjectIdentifier(sheet))?(response)
  }

  /// Draws the sheet or popover on top, without the glass and shadow that the window server adds.
  static func picture() -> NSBitmapImageRep? {
    guard let top = kept.last else { return nil }
    let view = (top as? NSWindow)?.contentView ?? (top as? NSPopover)?.contentViewController?.view
    guard let view else { return nil }
    if view.window == nil || view.frame.isEmpty {
      // A popover's view has no window until it is shown.
      let host = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: .borderless, backing: .buffered, defer: true)
      host.appearance = (top as? NSPopover)?.appearance
      host.contentView = view
      hosts.append(host)
    }
    view.layoutSubtreeIfNeeded()
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.effectiveAppearance.performAsCurrentDrawingAppearance {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
      NSColor.windowBackgroundColor.setFill()
      view.bounds.fill()
      NSGraphicsContext.restoreGraphicsState()
      view.cacheDisplay(in: view.bounds, to: image)
    }
    return image
  }

  /// A key by its code, or a letter, for the text field on the sheet or popover that was last pictured.
  static func press(_ key: String) {
    guard let top = kept.last, let window = (top as? NSWindow) ?? (top as? NSPopover)?.contentViewController?.view.window else { return print("nothing on top") }
    if !(window.firstResponder is NSTextView), let field = window.contentView?.first(NSTextField.self) { window.makeFirstResponder(field) }
    let named: [String: (UInt16, Int)] = ["up": (126, NSUpArrowFunctionKey), "down": (125, NSDownArrowFunctionKey), "left": (123, NSLeftArrowFunctionKey), "right": (124, NSRightArrowFunctionKey), "return": (36, 13), "esc": (53, 27)]
    let (code, character) = named[key].map { ($0.0, String(UnicodeScalar($0.1)!)) } ?? (0, key)
    for kind in [NSEvent.EventType.keyDown, .keyUp] {
      if let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: (123...126).contains(code) ? [.function, .numericPad] : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code) { window.sendEvent(event) }
    }
  }

  /// The app stays in the background, but its window gets the colours of the one in front.
  static func drawAsActive(_ window: NSWindow) {
    let yes: @convention(block) (NSObject) -> Bool = { _ in true }
    replace(#selector(getter: NSApplication.isActive), in: NSApplication.self) { _ in yes }
    for name in ["_hasActiveAppearance", "_hasActiveAppearanceIgnoringKeyFocus", "hasKeyAppearance", "hasMainAppearance", "_hasKeyAppearance", "_hasMainAppearance"] {
      let selector = NSSelectorFromString(name)
      if class_getInstanceMethod(NSWindow.self, selector) != nil { replace(selector) { _ in yes } }
    }
    let center = NotificationCenter.default
    center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
    center.post(name: NSWindow.didBecomeMainNotification, object: window)
    center.post(name: NSWindow.didBecomeKeyNotification, object: window)
    window.contentView?.superview?.needsDisplay = true
  }

  /// Ends the run when the window server says one of its windows is on a screen after all.
  private static func watch() {
    Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
      MainActor.assumeIsolated {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowOwnerPID as String] as? Int32 == getpid() && (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 {
          guard let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { continue }
          var displays: UInt32 = 0
          CGGetDisplaysWithRect(bounds, 0, nil, &displays)
          if displays > 0 {
            print("A window came onto the screen at \(bounds), so the run stops here.")
            exit(1)
          }
        }
      }
    }
  }

  private static func replace(_ selector: Selector, in type: AnyClass = NSWindow.self, with block: (IMP) -> Any) {
    guard let method = class_getInstanceMethod(type, selector) else { fatalError("\(type) has no \(selector)") }
    method_setImplementation(method, imp_implementationWithBlock(block(method_getImplementation(method))))
  }
}

/// The window of a test run, beyond every screen whatever AppKit makes of it.
final class OffscreenWindow: NSWindow {
  static let place = NSPoint(x: -20_000, y: -20_000)

  override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { NSRect(origin: Self.place, size: frame.size) }
  override func setFrame(_ frame: NSRect, display: Bool) { super.setFrame(NSRect(origin: Self.place, size: frame.size), display: display) }
  override func setFrame(_ frame: NSRect, display: Bool, animate: Bool) { setFrame(frame, display: display) }
  override func setFrameOrigin(_ point: NSPoint) { super.setFrameOrigin(Self.place) }
  override func setFrameTopLeftPoint(_ point: NSPoint) {}
  override func center() {}

  override var canBecomeKey: Bool { false }
  // Draws as the active window without being it.
  override var isKeyWindow: Bool { true }
  override var isMainWindow: Bool { true }
}
