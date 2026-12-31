import AppKit

/// The mouse, keyboard and camera of a seen test run (see `Studio.isSeen`). Everything stays inside
/// the app: events go into its own queue, and the pictures are of its own windows, so macOS asks nothing.
@MainActor enum Seen {
  static func perform(_ name: String, _ value: String, _ window: NSWindow) async {
    guard Studio.isSeen else { return print("\(name) needs O2_SEEN=1") }
    switch name {
    // A point counted from the top left of the main window: press:200x300, or press:200x300x2 for a double click.
    case "press", "right-press":
      let numbers = value.split(separator: "x").compactMap { Double($0) }
      let point = place(numbers[0], numbers[1], window)
      let isRight = name == "right-press"
      mouse(.mouseMoved, at: point)
      for count in 1...Int(numbers.count > 2 ? numbers[2] : 1) {
        mouse(isRight ? .rightMouseDown : .leftMouseDown, at: point, count: count)
        try? await Task.sleep(for: .milliseconds(60))
        mouse(isRight ? .rightMouseUp : .leftMouseUp, at: point, count: count)
      }
    // Moves the real pointer, for what macOS itself shows when it is near: point:20x0
    case "point":
      let numbers = value.split(separator: "x").compactMap { Double($0) }
      CGWarpMouseCursorPosition(CGPoint(x: numbers[0], y: numbers[1]))
      mouse(.mouseMoved, at: NSPoint(x: numbers[0], y: (NSScreen.screens.first?.frame.height ?? 0) - numbers[1]))
    // drag-to:200x300-200x500
    case "drag-to":
      let ends = value.split(separator: "-").map { $0.split(separator: "x").compactMap { Double($0) } }
      let (from, to) = (place(ends[0][0], ends[0][1], window), place(ends[1][0], ends[1][1], window))
      mouse(.leftMouseDown, at: from)
      for step in 1...20 {
        try? await Task.sleep(for: .milliseconds(20))
        let part = Double(step) / 20
        mouse(.leftMouseDragged, at: NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part))
      }
      mouse(.leftMouseUp, at: to)
    // A key by its code, with modifiers: press-key:cmd+shift+40
    case "press-key":
      let parts = value.split(separator: "+").map(String.init)
      var flags: CGEventFlags = []
      for (name, flag) in [("cmd", CGEventFlags.maskCommand), ("shift", .maskShift), ("alt", .maskAlternate), ("ctrl", .maskControl)] where parts.contains(name) { flags.insert(flag) }
      guard let code = parts.last.flatMap(UInt16.init) else { return print("no such key") }
      for isDown in [true, false] {
        guard let made = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: isDown) else { continue }
        made.flags = flags
        guard let plain = NSEvent(cgEvent: made), let event = NSEvent.keyEvent(
          with: plain.type, location: .zero, modifierFlags: plain.modifierFlags, timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: (NSApp.keyWindow ?? window).windowNumber, context: nil, characters: plain.characters ?? "",
          charactersIgnoringModifiers: plain.charactersIgnoringModifiers ?? "", isARepeat: false, keyCode: code) else { continue }
        NSApp.postEvent(event, atStart: false)
      }
    case "screen":
      guard let image = picture() else { return print("no picture") }
      try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: value))
    default:
      print("[\(value)] active", NSApp.isActive, "| key", NSApp.keyWindow.map { "\(type(of: $0)) \($0.title)" } ?? "none", "| focus", NSApp.keyWindow?.firstResponder.map { "\(type(of: $0))" } ?? "none")
      for (number, frame, layer) in windows() { print("  \(number) \(frame) layer \(layer)", NSApp.window(withWindowNumber: number).map { "\(type(of: $0))" } ?? "-") }
    }
  }

  private static func place(_ x: Double, _ y: Double, _ window: NSWindow) -> NSPoint { NSPoint(x: window.frame.minX + x, y: window.frame.maxY - y) }

  /// The app's windows on the screen, front to back, in the window server's coordinates.
  private static func windows() -> [(number: Int, frame: CGRect, layer: Int)] {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return all.compactMap { entry in
      guard entry[kCGWindowOwnerPID as String] as? Int32 == getpid(), entry[kCGWindowAlpha as String] as? Double ?? 1 > 0,
        let number = entry[kCGWindowNumber as String] as? Int, let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
        let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
      return (number, frame, entry[kCGWindowLayer as String] as? Int ?? 0)
    }
  }

  private static func mouse(_ type: NSEvent.EventType, at point: NSPoint, count: Int = 1) {
    let height = NSScreen.screens.first?.frame.height ?? 0
    guard let hit = windows().first(where: { $0.frame.contains(CGPoint(x: point.x, y: height - point.y)) }) else { return print("nothing at \(point)") }
    let origin = NSPoint(x: hit.frame.minX, y: height - hit.frame.maxY)
    guard let event = NSEvent.mouseEvent(
      with: type, location: NSPoint(x: point.x - origin.x, y: point.y - origin.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: hit.number, context: nil, eventNumber: 0, clickCount: count, pressure: type == .leftMouseUp || type == .mouseMoved ? 0 : 1) else { return }
    NSApp.postEvent(event, atStart: false)
  }

  /// All of the app's windows as they lie on the screen, with nothing of any other app.
  private static func picture() -> CGImage? {
    typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
    let shown = windows().filter { $0.layer < 200 && $0.layer != 24 }
    var numbers = shown.map { UnsafeRawPointer(bitPattern: $0.number) }
    guard let list = CFArrayCreate(nil, &numbers, numbers.count, nil) else { return nil }
    return unsafeBitCast(symbol, to: Capture.self)(.null, list, 0)?.takeRetainedValue()
  }
}
