import AppKit
import T3Kit

/// Runs the app unseen, for screenshots and checks during development: no Dock icon, a window
/// placed beyond every screen, and never the active app.
///
/// `O2_STUDIO` is a list of steps such as `thread:Sync offline;wait:2;shot:thread.png;quit`.
struct Studio {
  let steps: [String]
  let store: SessionStore

  static let isRunning = fromEnvironment() != nil

  static func fromEnvironment() -> Studio? {
    let environment = ProcessInfo.processInfo.environment
    guard let script = environment["O2_STUDIO"], let session = environment["O2_SESSION"] else { return nil }
    return Studio(
      steps: script.split(separator: ";").map(String.init), store: SessionStore(url: URL(filePath: session)))
  }

  func run(window: NSWindow, model: AppModel) {
    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
    window.orderBack(nil)
    Task {
      for step in steps {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        await perform(parts[0], parts.count > 1 ? parts[1] : "", window, model)
      }
    }
  }

  private func perform(_ name: String, _ value: String, _ window: NSWindow, _ model: AppModel) async {
    switch name {
    case "wait": try? await Task.sleep(for: .seconds(Double(value) ?? 1))
    case "size":
      let numbers = value.split(separator: "x").compactMap { Double($0) }
      window.setContentSize(NSSize(width: numbers[0], height: numbers[1]))
    case "dark": window.appearance = NSAppearance(named: .darkAqua)
    case "light": window.appearance = NSAppearance(named: .aqua)
    case "thread":
      let found = model.servers.flatMap(\.shell.threads.values).first { $0.title.localizedStandardContains(value) }
      if let found { model.destination = .thread(found.ref) } else { print("no thread named \(value)") }
    case "new": model.newThread()
    case "feature": model.destination = Feature(rawValue: value).map(Destination.notBuilt)
    case "details": model.showsDetails.toggle()
    case "terminal": model.showsTerminal.toggle()
    case "inspector": model.showsInspector.toggle()
    case "draft": model.draft = value
    case "send": await model.send()
    case "transcript": Self.find(TranscriptTextView.self, in: window)?.studio(value)
    case "click":
      let numbers = value.split(separator: "x").compactMap { Double($0) }
      click(NSPoint(x: numbers[0], y: window.frame.height - numbers[1]), in: window)
    case "drag":
      let numbers = value.split { "x>".contains($0) }.compactMap { Double($0) }
      let height = window.frame.height
      let answer = await FakeDrag.run(
        from: NSPoint(x: numbers[0], y: height - numbers[1]), to: NSPoint(x: numbers[2], y: height - numbers[3]), in: window,
        midway: { shoot(window, to: ".dev/shots/drag.png") })
      print("drag:", answer)
    case "order":
      let shelves = model.shelves(now: .now)
      print("[\(value)]", ThreadSummary.Shelf.allCases.map { shelf in "\(shelf): " + shelves[shelf].map { String($0.title.prefix(9)) }.joined(separator: ", ") }.joined(separator: " | "), "| problem", model.problem ?? "none")
    case "focus": print("focus:", window.firstResponder.map { String(describing: type(of: $0)) } ?? "none")
    case "shot": shoot(window, to: value)
    case "pair": do { try await model.pair(link: value) } catch { print("pairing failed:", error.localizedDescription) }
    case "type": Self.find(PromptTextView.self, in: window)?.insertText(value, replacementRange: NSRange(location: NSNotFound, length: 0))
    case "return": Self.find(PromptTextView.self, in: window)?.doCommand(by: #selector(NSResponder.insertNewline))
    case "decide", "answer":
      guard let thread = model.openThread, let request = thread.pending.first else { return print("nothing pending") }
      if case .questions(let questions) = request.kind {
        let answers = questions.map { ($0.id, JSON.string($0.options.first?.value ?? value)) }
        await model.perform(.answer(threadId: thread.id.id, requestId: request.id, answers: Dictionary(answers) { $1 }))
      } else {
        await model.perform(.decide(threadId: thread.id.id, requestId: request.id, decision: value))
      }
    case "queue": await model.send(.queue)
    case "unqueue":
      if let thread = model.openThread, let first = thread.detail.queued.first { await model.perform(.unqueue(threadId: thread.id.id, runId: first.id)) }
    case "stop": model.stop()
    case "state":
      let thread = model.openThread
      let last = thread?.blocks.last.map { String(String(describing: $0).prefix(70)) } ?? "-"
      print(
        "[\(value)]", model.servers.map { "\($0.name) \($0.status) \($0.shell.threads.count) threads" }, "|", model.selectedThread?.title ?? "none", "|",
        model.selectedThread?.status.rawValue ?? "-", "| pending", thread?.pending.count ?? 0, "| queued", thread?.detail.queued.count ?? 0,
        "| running", thread?.detail.activeRun != nil, "| draft", model.draft.debugDescription, "| problem", model.problem ?? "none", "| last", last)
    case "this-mac": do { try await model.connectThisMac() } catch { print("connecting failed:", error.localizedDescription) }
    case "settings": model.destination = .settings
    case "shelf": ThreadSummary.Shelf(rawValue: value).map(model.toggle)
    case "settle":
      if let thread = model.servers.flatMap(\.shell.threads.values).first(where: { !$0.isSettled && $0.title.localizedStandardContains(value) }) {
        await model.perform(.settle(threadId: thread.id), on: model.server(thread.serverId))
      }
    case "search": model.search = value
    case "remove": if let server = model.servers.last { model.remove(server) }
    case "add-project": await model.addProject(at: URL(filePath: value))
    case "stream": await Self.measureStream(model, seconds: Double(value) ?? 5)
    case "quit": NSApp.terminate(nil)
    default: print("unknown step \(name)")
    }
  }

  /// A click at a point in the window, delivered to it directly. The pointer stays where it is.
  private func click(_ point: NSPoint, in window: NSWindow) {
    func event(_ type: NSEvent.EventType) -> NSEvent? {
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }
    guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
    // Lists wait for the release inside the press, so it has to be on its way already.
    NSApp.postEvent(up, atStart: false)
    window.sendEvent(down)
    window.displayIfNeeded()
    CATransaction.flush()
  }

  static func find<Kind: NSView>(_ kind: Kind.Type, in window: NSWindow) -> Kind? {
    func search(_ view: NSView) -> Kind? {
      if let found = view as? Kind { return found }
      for child in view.subviews { if let found = search(child) { return found } }
      return nil
    }
    return window.contentView.flatMap(search)
  }

  /// Asks the window server for this one window, which draws glass and blur as they really look.
  /// A process may always read its own windows, so this needs no screen recording permission.
  private func shoot(_ window: NSWindow, to path: String) {
    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return print("no capture") }
    let capture = unsafeBitCast(symbol, to: Capture.self)
    let onlyThisWindow: UInt32 = 1 << 3
    let withoutShadow: UInt32 = 1 << 0
    guard let image = capture(.null, onlyThisWindow, UInt32(window.windowNumber), withoutShadow)?.takeRetainedValue() else { return print("no image") }
    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
  }
}

final class OffscreenWindow: NSWindow {
  override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
  override var canBecomeKey: Bool { false }
  // Draws as the active window without being it.
  override var isKeyWindow: Bool { true }
  override var isMainWindow: Bool { true }
}

extension Studio {
  /// Scrolls through the transcript as fast as it will draw and reports the time per frame.
  static func measureScroll(_ scroll: NSScrollView) {
    guard let document = scroll.documentView else { return }
    let clock = ContinuousClock()
    var times: [Duration] = []
    let steps = 200
    let reach = document.frame.height - scroll.contentView.bounds.height
    for step in 0..<steps {
      let time = clock.measure {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: reach * Double(step) / Double(steps)))
        scroll.reflectScrolledClipView(scroll.contentView)
        scroll.window?.displayIfNeeded()
        CATransaction.flush()
      }
      times.append(time)
    }
    times.sort()
    print("scroll frame: median", times[steps / 2], "95th", times[steps * 95 / 100], "worst", times[steps - 1])
  }
}

extension Studio {
  /// Watches the main thread while an answer streams: how long it was busy, and its longest stall.
  static func measureStream(_ model: AppModel, seconds: Double) async {
    let clock = ContinuousClock()
    let start = clock.now
    var before = usage()
    let first = before
    var worst = Duration.zero
    while clock.now - start < .seconds(seconds) {
      let tick = clock.now
      try? await Task.sleep(for: .milliseconds(4))
      worst = max(worst, clock.now - tick)
      before = usage()
    }
    print("main thread busy \(Int((before - first) / seconds * 100))%, longest stall \(worst), running \(model.openThread?.detail.activeRun != nil)")
  }

  private static func usage() -> Double {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
  }
}

/// A drag without the pointer: it asks the list for the row's contents and offers them to the view
/// under the end point, with the same calls the system makes.
private final class FakeDrag: NSObject, @preconcurrency NSDraggingInfo {
  let window: NSWindow
  let draggingPasteboard = NSPasteboard(name: .init("no.okal.o2code.studio"))
  var draggingLocation: NSPoint

  init(window: NSWindow, at point: NSPoint) {
    self.window = window
    draggingLocation = point
  }

  static func run(from: NSPoint, to: NSPoint, in window: NSWindow, midway: () -> Void) async -> String {
    var view = window.contentView?.superview?.hitTest(from)
    while let next = view, !(next is NSOutlineView) { view = next.superview }
    guard let list = view as? NSOutlineView else { return "no list there" }
    let row = list.row(at: list.convert(from, from: nil))
    guard row >= 0, let item = list.item(atRow: row) else { return "no row there" }
    guard let writer = list.dataSource?.outlineView?(list, pasteboardWriterForItem: item) else { return "row can't be dragged" }
    let drag = FakeDrag(window: window, at: from)
    drag.draggingPasteboard.clearContents()
    drag.draggingPasteboard.writeObjects([writer])
    drag.source = list
    // The places to drop appear now, and the rows move.
    try? await Task.sleep(for: .milliseconds(200))
    drag.draggingLocation = to
    let types = Set(drag.draggingPasteboard.types ?? [])
    /// The innermost view that takes such a drag, as the system would find it.
    func taker(_ view: NSView) -> NSView? {
      guard !view.isHidden, view.bounds.contains(view.convert(to, from: nil)) else { return nil }
      for child in view.subviews.reversed() { if let found = taker(child) { return found } }
      return types.isDisjoint(with: view.registeredDraggedTypes) ? nil : view
    }
    guard let target = window.contentView?.superview.flatMap(taker) else { return "nothing takes it there" }
    let name = String(describing: type(of: target))
    _ = target.draggingEntered(drag)
    if ProcessInfo.processInfo.environment["O2_SCAN"] != nil {
      // Where between two rows the list would take it.
      var line = ""
      for step in 0..<70 {
        drag.draggingLocation = NSPoint(x: to.x, y: to.y - Double(step) * 2)
        line += target.draggingUpdated(drag).isEmpty ? "." : "#"
      }
      print("scan:", line)
      drag.draggingLocation = to
    }
    let operation = target.draggingUpdated(drag)
    try? await Task.sleep(for: .milliseconds(100))
    midway()
    guard !operation.isEmpty else {
      target.draggingExited(drag)
      return "refused by \(name)"
    }
    guard target.prepareForDragOperation(drag), target.performDragOperation(drag) else { return "not performed by \(name)" }
    target.concludeDragOperation(drag)
    return "dropped on \(name)"
  }

  var source: Any?
  var draggingSource: Any? { source }
  var draggingDestinationWindow: NSWindow? { window }
  var draggingSourceOperationMask: NSDragOperation { [.move, .copy, .generic] }
  var draggedImageLocation: NSPoint { draggingLocation }
  var draggedImage: NSImage? { nil }
  var draggingSequenceNumber: Int { 1 }
  var draggingFormation = NSDraggingFormation.default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  func slideDraggedImage(to screenPoint: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}
