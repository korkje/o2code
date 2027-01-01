#if DEBUG
import AppKit
import O2Core
import SwiftTerm
import T3Kit

/// Steps for dev/studio.sh. `term:<line>` types a line into the focused terminal; a few words do more.
enum TerminalStudio {
  /// While set, links are printed instead of opened, so a test never starts a browser or an editor.
  private static var holdsLinks = false

  static func add(to app: inout Extensions) {
    app.linkHandlers.append { url, _ in
      if holdsLinks { print("link:", url.absoluteString) }
      return holdsLinks
    }
    app.studioSteps["term"] = { value, window, model in
      @MainActor func screens(_ view: NSView) -> [Screen] {
        (view as? Screen).map { [$0] } ?? view.subviews.flatMap(screens)
      }
      let all = window.contentView.map(screens) ?? []
      if value.hasPrefix("request=") { return await request(String(value.dropFirst(8)), window: window, model: model, screens: { window.contentView.map(screens) ?? [] }) }
      let focused = window.firstResponder as? Screen
      guard let screen = focused ?? all.first(where: { $0.session?.tabs?.selected == $0.session?.id }), let session = screen.session
      else { return print("No terminal, drawer", model.showsTerminal) }
      let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
      let argument = parts.count > 1 ? parts[1] : ""
      /// The view point of the middle of a cell that starts the last visible match of a text.
      @MainActor func locate(_ text: String) -> (point: NSPoint, row: Int, column: Int)? {
        let rows = screen.terminalContentSnapshot(region: .viewport)?.rows ?? []
        for (row, line) in rows.enumerated().reversed() {
          guard let range = line.text.range(of: text) else { continue }
          let column = line.text.distance(from: line.text.startIndex, to: range.lowerBound)
          let cell = screen.cellSize
          return (NSPoint(x: (CGFloat(column) + 0.5) * cell.width, y: screen.frame.height - (CGFloat(row) + 0.5) * cell.height), line.absoluteRow, column)
        }
        return nil
      }
      switch parts[0] {
      case "type": screen.send(txt: argument + "\r")
      case "restart": session.retry(restart: true)
      case "clearHistory": await session.call("clear")
      case "reconnect": model.server?.connection?.close()
      case "screens":
        print("screens:", all.map { "\($0.session?.id ?? "?") \($0.terminalDimensions.cols)x\($0.terminalDimensions.rows)\($0 === focused ? " focused" : "")" })
      case "tabs":
        let tabs = session.tabs
        print("tabs:", tabs?.groups.map { "\($0.items.map(\.label).joined(separator: "+"))\($0.stacked ? " stacked" : "")" } ?? [], "selected", tabs?.current?.label ?? "-", "drawer", model.showsTerminal, "inspector", model.showsInspector, "panels", model.panels.open.map(\.title))
      case "dump":
        print("dump:", session.id, session.label, session.status, session.problem ?? "ok", screen.terminalDimensions, "capacity", screen.viewport?.capacity as Any, "mouse", screen.terminalInputStateSnapshot()?.mouseMode as Any)
        print((screen.terminalContentSnapshot(region: .viewport)?.rows ?? []).map(\.text).joined(separator: "\n").trimmingCharacters(in: .newlines))
      case "history":
        let rows = screen.terminalContentSnapshot(region: .all)?.rows ?? []
        print("history:", rows.count, "rows; lines starting with", argument, rows.filter { $0.text.hasPrefix(argument) }.count)
      case "draw":
        // With no display link a frame is built on one pass and shown on the next.
        for _ in 0..<2 {
          for item in all {
            item.viewDidUnhide()
            item.displayIfNeeded()
          }
          try? await Task.sleep(for: .milliseconds(300))
        }
      case "select":
        // From the start of the first text to the end of the second.
        let ends = argument.components(separatedBy: "..")
        guard let from = locate(ends[0]), let to = locate(ends.last!) else { return print("select: not found") }
        screen.setSelectionRange(start: Position(col: from.column, row: from.row), end: Position(col: to.column + ends.last!.count, row: to.row))
        print("selected:", screen.getSelection()?.debugDescription ?? "nothing")
      case "attach":
        screen.attachSelection()
        let context = model.contexts.last
        print("attached:", context?.kind ?? "-", context?.label ?? "none", context?.fields["text"]?.string?.debugDescription ?? "")
      case "hover", "click":
        holdsLinks = true
        guard let at = locate(argument) else { return print(parts[0], "not found", argument) }
        if parts[0] == "click" {
          await screen.follow(at.point)
        } else {
          screen.hover(screen.convert(at.point, to: nil), command: true)
          try? await Task.sleep(for: .milliseconds(500))
          print("hovered:", screen.hovered ?? "nothing")
        }
      case "find":
        // SwiftTerm shares the query through the find pasteboard, so the person's own goes back after.
        let board = NSPasteboard(name: .find)
        let kept = board.string(forType: .string)
        defer {
          board.clearContents()
          if let kept { board.setString(kept, forType: .string) }
        }
        screen.findText()
        @MainActor func field(_ view: NSView) -> NSSearchField? { (view as? NSSearchField) ?? view.subviews.lazy.compactMap(field).first }
        @MainActor func labels(_ view: NSView) -> [String] { ((view as? NSTextField).map { $0 is NSSearchField ? [] : [$0.stringValue] } ?? []) + view.subviews.flatMap(labels) }
        if let search = field(screen) {
          search.stringValue = argument
          search.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: search))
          try? await Task.sleep(for: .milliseconds(500))
          let bar = search.superview?.superview
          print("find:", bar.map(labels) ?? [], "selected", screen.getSelection()?.debugDescription ?? "nothing", "bar", bar?.superview?.frame.size ?? .zero, "in", screen.frame.size)
          // Return steps on, then back again, and Escape closes.
          let keys: [Selector] = [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.cancelOperation(_:))]
          for key in keys {
            _ = search.delegate?.control?(search, textView: NSTextView(), doCommandBy: key)
            print("find after \(key):", bar.map(labels) ?? [], "closed", bar?.superview?.isHidden ?? false, "focus back", window.firstResponder === screen)
          }
        } else {
          print("find: no field")
        }
      case "press", "cmdpress":
        // Real mouse events through the window, for mouse reporting and ⌘-click.
        holdsLinks = true
        guard let at = locate(argument) else { return print(parts[0], "not found", argument) }
        let point = screen.convert(at.point, to: nil)
        @MainActor func event(_ type: NSEvent.EventType) -> NSEvent? {
          NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: parts[0] == "cmdpress" ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
        NSApp.postEvent(up, atStart: false)
        window.sendEvent(down)
        try? await Task.sleep(for: .milliseconds(700))
      case "pull":
        // Drags the drawer's handle up by this many points, down if negative.
        let top = screen.convert(NSPoint(x: screen.bounds.midX, y: screen.isFlipped ? 0 : screen.bounds.height), to: nil)
        let from = NSPoint(x: top.x, y: top.y + 34 - 3)
        let to = NSPoint(x: from.x, y: from.y + (Double(argument) ?? 0))
        for (type, at) in [(NSEvent.EventType.leftMouseDown, from), (.leftMouseDragged, NSPoint(x: from.x, y: (from.y + to.y) / 2)), (.leftMouseDragged, to), (.leftMouseUp, to)] {
          guard let event = NSEvent.mouseEvent(
            with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
          window.sendEvent(event)
          try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(500))
        print("pull: height", UserDefaults.standard.double(forKey: "terminal.height"), "rows", screen.terminalDimensions.rows)
      case "sweep":
        // A mouse drag from the start of one text to another, without touching the pasteboard.
        let ends = argument.components(separatedBy: "..")
        guard ends.count == 2, let first = locate(ends[0]), let last = locate(ends[1]) else { return print("sweep: not found", argument) }
        let from = screen.convert(first.point, to: nil), to = screen.convert(last.point, to: nil)
        for (type, at) in [(NSEvent.EventType.leftMouseDown, from), (.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: to.y)), (.leftMouseDragged, to), (.leftMouseUp, to)] {
          guard let event = NSEvent.mouseEvent(
            with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
          if type == .leftMouseDown {
            screen.mouseDown(with: event)
          } else if type == .leftMouseUp {
            screen.mouseUp(with: event)
          } else {
            screen.mouseDragged(with: event)
          }
          try? await Task.sleep(for: .milliseconds(100))
        }
        print("sweep:", screen.getSelection()?.debugDescription ?? "nothing")
      case "dead":
        // What AppKit does for a dead key: the accent is marked, then the next letter replaces it.
        let none = NSRange(location: NSNotFound, length: 0)
        screen.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        print("marked:", screen.hasMarkedText())
        screen.insertText("é", replacementRange: none)
        print("marked:", screen.hasMarkedText())
      case "keys":
        // `keys=28:[:option` presses the key with that code, which types that text with those modifiers.
        for press in argument.split(separator: " ") {
          let fields = press.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
          guard let code = UInt16(fields[0]) else { continue }
          let text = fields.count > 1 ? fields[1] : ""
          var flags: NSEvent.ModifierFlags = []
          for name in fields.dropFirst(2) {
            if name == "option" { flags.insert(.option) }
            if name == "shift" { flags.insert(.shift) }
            if name == "command" { flags.insert(.command) }
            if name == "control" { flags.insert(.control) }
          }
          guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { continue }
          if !screen.handle(event) { screen.keyDown(with: event) }
          try? await Task.sleep(for: .milliseconds(150))
        }
      case "measure": await measure(session, argument.isEmpty ? "seq 1 100000" : argument)
      default:
        if TerminalFeature.actions.contains(where: { $0.0 == value }) { screen.run(value) }
        else { screen.send(txt: value + "\r") }
      }
    }
  }

  /// What a project script does: asks for a terminal, which the server lists a moment later.
  private static func request(_ id: String, window: NSWindow, model: AppModel, screens: () -> [Screen]) async {
    model.requestedTerminal = id
    model.showsTerminal = true
    try? await Task.sleep(for: .seconds(2))
    var selected: String { screens().compactMap(\.session?.tabs?.selected).first ?? "-" }
    print("request: waiting", model.requestedTerminal ?? "nothing", "selected", selected)
    if let thread = model.selectedThread, let project = model.project(thread.projectRef) {
      _ = try? await model.server?.connection?.call("terminal.open", ["threadId": .string(thread.id), "terminalId": .string(id), "cwd": .string(project.path)])
    }
    try? await Task.sleep(for: .seconds(1))
    print("request:", model.requestedTerminal ?? "taken", "selected", selected)
  }

  private static func measure(_ session: Session, _ command: String) async {
    let clock = ContinuousClock()
    let start = clock.now
    var worst = Duration.zero
    var ticks = 0
    let token = Int.random(in: 1...100000)
    session.screen?.resetDiagnostics()
    session.write("\(command) && echo DONE-$((\(token)+7))\r")
    while start.duration(to: clock.now) < .seconds(120) {
      let before = clock.now
      try? await Task.sleep(for: .milliseconds(10))
      // Studio windows have no screen to supply a display link.
      session.screen?.viewDidUnhide()
      session.screen?.displayIfNeeded()
      worst = max(worst, before.duration(to: clock.now))
      ticks += 1
      if ticks % 10 == 0, session.screen?.terminalStateSnapshot().visibleRows.contains(where: { $0.text.contains("DONE-\(token + 7)") }) == true { break }
    }
    print("\(command):", start.duration(to: clock.now), "worst 10 ms tick:", worst, "ticks:", ticks, "frames:", session.screen?.diagnostics.renders ?? 0)
  }
}
#endif
