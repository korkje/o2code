import AppKit
import O2Core
import SwiftTerm
import SwiftUI
import T3Kit

struct Surface: NSViewRepresentable {
  let screen: Screen
  let focus: Int?
  @Environment(\.colorScheme) var scheme

  func makeNSView(context: Context) -> Viewport {
    let host = Viewport()
    host.addSubview(screen)
    return host
  }

  func updateNSView(_ host: Viewport, context: Context) {
    let view = screen
    view.theme(dark: scheme == .dark)
    if let focus, focus > 0, view.focus != focus {
      view.focus = focus
      DispatchQueue.main.async { [weak view] in
        guard let view, view.session?.tabs?.selected == view.session?.id else { return }
        view.window?.makeFirstResponder(view)
      }
    }
  }
}

// T3 takes the smallest grid across viewers. Report our capacity even when another viewer limits it.
final class Viewport: NSView {
  private(set) var capacity: TerminalDimensions?
  var shared: TerminalDimensions? {
    didSet { if oldValue != shared { needsLayout = true } }
  }

  override func layout() {
    super.layout()
    guard let screen = subviews.first as? Screen, bounds.width > 0, bounds.height > 0 else { return }
    let cell = screen.cellSize
    guard cell.width > 0, cell.height > 0 else { return }
    let available = TerminalDimensions(cols: max(1, Int(bounds.width / cell.width)), rows: max(1, Int(bounds.height / cell.height)))
    if available != capacity {
      capacity = available
      screen.session?.resize(available)
    }
    // Half a point over, so the division back to whole cells cannot lose one to rounding.
    let w = min(bounds.width, CGFloat(shared?.cols ?? available.cols) * cell.width + 0.5)
    let h = min(bounds.height, CGFloat(shared?.rows ?? available.rows) * cell.height + 0.5)
    let frame = NSRect(x: 0, y: bounds.height - h, width: w, height: h)
    if screen.frame.origin != frame.origin { screen.setFrameOrigin(frame.origin) }
    if screen.frame.size != frame.size { screen.setFrameSize(frame.size) }
  }
}

/// Reads the pointer over a terminal for the links under it, beside SwiftTerm's own tracking.
private final class Pointer: NSResponder {
  weak var screen: Screen?
  override func mouseMoved(with event: NSEvent) { screen?.hover(event.locationInWindow, command: event.modifierFlags.contains(.command)) }
  override func mouseExited(with event: NSEvent) { screen?.unhover() }
}

final class Screen: TerminalView {
  var viewport: Viewport? { superview as? Viewport }

  var cellSize: CGSize {
    let size = getOptimalFrameSize().size
    let grid = terminalDimensions
    return CGSize(width: size.width / CGFloat(max(1, grid.cols)), height: size.height / CGFloat(max(1, grid.rows)))
  }

  func applyGrid(_ value: JSON) {
    guard let cols = value["cols"]?.int, let rows = value["rows"]?.int,
          (1...1000).contains(cols), (1...500).contains(rows) else { return }
    viewport?.shared = TerminalDimensions(cols: cols, rows: rows)
    viewport?.layoutSubtreeIfNeeded()
  }

  weak var session: Session?
  var focus: Int?
  private var dark: Bool?

  func theme(dark: Bool) {
    guard self.dark != dark else { return }
    self.dark = dark
    NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
      nativeForegroundColor = NSColor.textColor.usingColorSpace(.sRGB) ?? .textColor
      nativeBackgroundColor = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? .textBackgroundColor
      caretColor = nativeForegroundColor
      caretTextColor = nativeBackgroundColor
      selectedTextBackgroundColor = .selectedTextBackgroundColor
      selectedTextForegroundColor = .selectedTextColor
    }
    collapseBrightColorsToBase = false
    installColors(palette(dark: dark).map {
      SwiftTerm.Color(red8: UInt16($0 >> 16), green8: UInt16(($0 >> 8) & 255), blue8: UInt16($0 & 255))
    })
  }

  // SwiftTerm sends parser replies through this hook and keyboard input through its delegate.
  nonisolated override func send(source: SwiftTerm.Terminal, data: ArraySlice<UInt8>) {
    let text = String(decoding: data, as: UTF8.self)
    Task { @MainActor [weak self] in self?.session?.write(text, reply: true) }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else { return }
    Task { [weak self] in
      guard let self, let session, let tabs = session.tabs, tabs.selected == session.id, tabs.focus > 0 else { return }
      window?.makeFirstResponder(self)
    }
  }

  // MARK: Links

  private var tracker: Pointer?
  private var underlines: [NSView] = []
  private(set) var hovered: String?
  private var hovering: Task<Void, Never>?
  private var press: NSPoint?
  private var opened = false

  func trackLinks() {
    let tracker = Pointer()
    tracker.screen = self
    self.tracker = tracker
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: tracker))
  }

  /// The links under a point of this view, longest reading first, with the line they are on.
  func links(at point: NSPoint) -> (line: WrappedLine, top: Int, links: [TerminalLink])? {
    let cell = cellSize
    guard cell.width > 0, cell.height > 0, bounds.contains(point) else { return nil }
    let visible = terminalContentSnapshot(region: .viewport)?.rows ?? []
    let row = Int((frame.height - point.y) / cell.height), column = Int(point.x / cell.width)
    guard visible.indices.contains(row) else { return nil }
    let at = visible[row].absoluteRow
    guard let rows = terminalContentSnapshot(region: .rows(max(0, at - 30)..<(at + 30)))?.rows,
          var first = rows.firstIndex(where: { $0.absoluteRow == at }) else { return nil }
    let index = first
    while first > 0 && rows[first].isWrapped { first -= 1 }
    var last = index
    while last + 1 < rows.count && rows[last + 1].isWrapped { last += 1 }
    let line = WrappedLine(rows: rows[first...last].map { $0.cells.map(Self.text) })
    let offset = line.offset(row: index - first, column: column)
    let found = terminalLinks(line.text).filter { $0.start <= offset && offset < $0.end }
    return (line, rows[first].absoluteRow - visible[0].absoluteRow, found)
  }

  /// What a cell adds to the line. The second cell of a wide character holds nothing of its own.
  private static func text(_ cell: TerminalCellSnapshot) -> String {
    if cell.width == 0 { return "" }
    return cell.text.isEmpty || cell.text == "\0" ? " " : cell.text
  }

  /// The first of the candidates that is a web address or names a file that exists, as in T3.
  private func resolve(_ links: [TerminalLink]) async -> (link: TerminalLink, url: URL)? {
    guard let session else { return nil }
    for link in links {
      if link.kind == .url {
        if let url = URL(string: link.text) { return (link, url) }
      } else if let target = fileTarget(link.text, cwd: session.cwd), await exists(target.path) {
        return (link, URL(fileURLWithPath: target.text))
      }
    }
    return nil
  }

  private func exists(_ path: String) async -> Bool {
    // A network path would make a Windows server sign in to whatever host the output named.
    if path.hasPrefix("\\\\") || path.hasPrefix("//") || path.utf16.count > 4096 { return false }
    let result = try? await session?.connection?.call("filesystem.getMetadata", ["paths": [.string(path)]])
    return ["file", "directory"].contains(result?["entries"]?.array?.first?["kind"]?.string)
  }

  func hover(_ location: NSPoint, command: Bool) {
    hovering?.cancel()
    guard command, let found = links(at: convert(location, from: nil)), !found.links.isEmpty else { return unhover() }
    hovering = Task {
      let match = await resolve(found.links)
      if Task.isCancelled { return }
      guard let match else { return unhover() }
      underline(found.line.cells(match.link.start, match.link.end).map { (found.top + $0.row, $0.columns) })
      hovered = match.url.absoluteString
      toolTip = match.url.isFileURL ? match.url.path(percentEncoded: false) : match.link.text
      refreshPointer(modifiers: .command)
    }
  }

  func unhover() {
    hovering?.cancel()
    guard hovered != nil else { return }
    hovered = nil
    toolTip = nil
    underline([])
    refreshPointer()
  }

  override func pointerCursor(modifiers: NSEvent.ModifierFlags) -> NSCursor {
    hovered == nil ? super.pointerCursor(modifiers: modifiers) : .pointingHand
  }

  private func underline(_ runs: [(Int, Range<Int>)]) {
    underlines.forEach { $0.removeFromSuperview() }
    let cell = cellSize
    underlines = runs.map { row, columns in
      let line = NSView(frame: NSRect(
        x: CGFloat(columns.lowerBound) * cell.width, y: frame.height - CGFloat(row + 1) * cell.height,
        width: CGFloat(columns.count) * cell.width, height: 1))
      line.wantsLayer = true
      line.layer?.backgroundColor = nativeForegroundColor.cgColor
      addSubview(line)
      return line
    }
  }

  /// Opens the link under a point. Web links go to the browser, files to the editor.
  func follow(_ point: NSPoint) async {
    guard let found = links(at: point), let match = await resolve(found.links) else { return }
    session?.model?.open(link: match.url)
  }

  func openedByTerminal() { opened = true }

  override func mouseDown(with event: NSEvent) {
    if let session { session.tabs?.selected = session.id }
    press = event.locationInWindow
    super.mouseDown(with: event)
  }

  override func mouseUp(with event: NSEvent) {
    opened = false
    super.mouseUp(with: event)
    // A link the program marked itself has been opened by now; a drag is a selection.
    guard !opened, event.modifierFlags.contains(.command), let press,
          hypot(event.locationInWindow.x - press.x, event.locationInWindow.y - press.y) < 4 else { return }
    let point = convert(event.locationInWindow, from: nil)
    Task { await follow(point) }
  }

  // MARK: Menu and commands

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    func add(_ name: String, _ selector: Selector, enabled: Bool = true) {
      let item = menu.addItem(withTitle: name, action: selector, keyEquivalent: "")
      item.target = self
      item.isEnabled = enabled
    }
    menu.autoenablesItems = false
    add("Add Selection to Message", #selector(attachSelection), enabled: selectionActive)
    menu.addItem(.separator())
    add("Copy", #selector(copy(_:)), enabled: selectionActive)
    add("Paste", #selector(paste(_:)))
    add("Select All", #selector(selectAll(_:)))
    menu.addItem(.separator())
    add("Jump to Latest", #selector(latest))
    add("Find…", #selector(findText))
    add("Clear Terminal", #selector(clear))
    add("Clear Scrollback", #selector(clearHistory))
    return menu
  }

  @objc func latest() { scroll(toPosition: 1) }
  @objc func clear() { send(txt: "\u{c}") }
  @objc func clearHistory() { Task { await session?.call("clear") } }
  @objc func findText() {
    // With nothing selected the bar opens on the last search, so start at its newest match.
    let fresh = !selectionActive
    find(.showFindPanel)
    if fresh { findBar?.newest() }
  }

  private var findBar: FindBar? { subviews.compactMap { $0 as? FindBar }.first }

  func find(_ action: NSFindPanelAction) {
    let item = NSMenuItem()
    item.tag = Int(action.rawValue)
    performFindPanelAction(item)
  }

  @objc func attachSelection() {
    guard let session, let text = getSelection(), let model = session.model else { return }
    let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    let range = selectedRange()
    let grid = terminalDimensions
    // SwiftTerm encodes the selection with the row count as its stride, so look for the row
    // near the quotient whose text at that column starts the selection.
    let stride = max(1, grid.rows)
    var row = range.location / stride
    let origin = terminalContentSnapshot(region: .rows(0..<0))?.capturedRange.lowerBound ?? 0
    var column = range.location - row * stride
    let first = lines.first ?? ""
    if !first.isEmpty {
      let low = max(0, row - grid.cols / stride - 1)
      for line in (terminalContentSnapshot(region: .rows((origin + low)..<(origin + row + 1)))?.rows ?? []).reversed() {
        let at = range.location - (line.absoluteRow - origin) * stride
        if at >= 0 && at < line.cells.count && line.cells.dropFirst(at).map(\.text).joined().hasPrefix(first.prefix(16)) {
          row = line.absoluteRow - origin
          column = at
          break
        }
      }
    }
    let rows = terminalContentSnapshot(region: .rows((origin + row)..<(origin + row + lines.count * 4 + text.utf16.count / max(1, grid.cols) + 4)))?.rows ?? []
    guard let span = selectedRows(lines, column: column, width: grid.cols, wrapped: { $0 < rows.count && rows[$0].isWrapped }) else { return }
    guard let context = selectionContext(text, lines: (row + span.start + 1)...(row + span.end + 1), id: session.id, label: session.label) else {
      model.problem = "Select up to 64,000 characters to add to your message."
      return
    }
    model.attach(context)
    selectNone()
    window?.makeFirstResponder(self)
  }
}

/// T3's terminal context record for a selection, or nil when it is longer than a message takes.
func selectionContext(_ text: String, lines: ClosedRange<Int>, id: String, label: String) -> DraftContext? {
  let content = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: CharacterSet(charactersIn: "\n"))
  guard !content.isEmpty, content.utf16.count <= 64_000 else { return nil }
  let (start, end) = (lines.lowerBound, lines.upperBound)
  return DraftContext(kind: "terminal", label: label + (start == end ? " line \(start)" : " lines \(start)-\(end)"), fields: [
    "terminalId": .string(id), "terminalLabel": .string(label), "lineStart": .number(Double(start)),
    "lineEnd": .number(Double(end)), "text": .string(content)
  ])
}

/// The 16 colours, in ANSI order. Each reads as text on the system's background, and the light ones
/// are mid tones so that black text reads on them too.
func palette(dark: Bool) -> [Int] {
  dark
    ? [0x46464a, 0xff6961, 0x50d878, 0xe9bb58, 0x63aaff, 0xda91f5, 0x49d6d3, 0xd6d6da,
       0x939399, 0xff9691, 0x89eea5, 0xffdc87, 0x98caff, 0xeab3ff, 0x88f0ef, 0xffffff]
    : [0x151518, 0xd4302b, 0x118241, 0x996300, 0x1a6ad0, 0xa53fb8, 0x007c87, 0x6e6e76,
       0x585861, 0xde3a37, 0x008a43, 0xa36a00, 0x1074ea, 0xb247c6, 0x00848f, 0x77777e]
}

extension Session: TerminalViewDelegate {
  func makeScreen(_ model: AppModel) -> Screen {
    if let screen { return screen }
    self.model = model
    let view = Screen(frame: CGRect(x: 0, y: 0, width: 640, height: 220), font: .monospacedSystemFont(ofSize: 13, weight: .regular))
    #if DEBUG
    if ProcessInfo.processInfo.environment["O2_STUDIO"] != nil { view.suspendsRenderingWhenNotVisible = false }
    #endif
    view.session = self
    view.terminalDelegate = self
    view.changeScrollback(5000)
    // A Norwegian keyboard types @ [ ] { } | \ with Option, so Option is Meta only on keys that type nothing.
    view.optionAsMetaKey = false
    view.optionAsMetaKeyForFunctionalKeys = true
    view.allowMouseReporting = true
    view.highlightsAllSearchMatches = true
    view.findBarProvider = { FindBar() }
    // SwiftTerm handles links a program marks; plain text follows T3's rules in Screen.
    view.linkReporting = .explicit
    view.trackLinks()
    view.setAccessibilityLabel(label)
    screen = view
    return view
  }

  func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
    source.superview?.needsLayout = true
  }

  func send(source: TerminalView, data: ArraySlice<UInt8>) {
    if let text = String(bytes: data, encoding: .utf8) {
      write(text)
    } else {
      write(String(data.map { Character(UnicodeScalar($0)) }), binary: true)
    }
  }

  func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
    screen?.openedByTerminal()
    guard let model else { return }
    if let link = URL(string: request.link), ["http", "https"].contains(link.scheme?.lowercased() ?? "") {
      model.open(link: link)
    } else if let target = fileTarget(request.link, cwd: cwd) {
      // Anything else is a file, so output can never start another app's scheme.
      model.open(link: URL(fileURLWithPath: target.text))
    }
  }

  func scrolled(source: TerminalView, position: Double) { screen?.unhover() }
  func setTerminalTitle(source: TerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
  func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  func clipboardCopy(source: TerminalView, content: Data) {}
  func clipboardRead(source: TerminalView) -> Data? { nil }
}
