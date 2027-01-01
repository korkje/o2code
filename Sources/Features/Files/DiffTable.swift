import AppKit
import O2Core
import SwiftUI

/// What the diff table asks the view around it to do.
struct DiffActions {
  var toggleFold: (String) -> Void
  var expand: (String, Int, ChangesStore.Direction) -> Void
  var retry: (String) -> Void
  var openFile: (String, Int?) -> Void
  var fileMenu: (String, Int?) -> [NSMenuItem]
  /// Comment on lines of one file, anchored at a view.
  var comment: (DiffFile, [DiffCell], NSView, NSRect) -> Void
  var editComment: (String, NSView, NSRect) -> Void
  var removeComment: (String) -> Void
  var picture: (String) async -> NSImage?
  var copyPath: (String) -> Void
  var find: (NSTextFinder.Action) -> Void
}

/// A match of the find bar.
struct DiffMatch: Equatable {
  var path: String
  var old: Int?
  var new: Int?
  var range: NSRange
}

struct DiffTable: NSViewRepresentable {
  let store: ChangesStore
  let split: Bool
  let wrap: Bool
  let comments: [LineAnchor: [String]]
  let commentText: [String: String]
  /// Files left out, such as tests.
  var hidden: Set<String> = []
  let query: String
  let match: DiffMatch?
  let actions: DiffActions

  func makeCoordinator() -> DiffCoordinator { DiffCoordinator() }

  func makeNSView(context: Context) -> NSScrollView { context.coordinator.make() }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    // Reading these here makes SwiftUI call again when they change.
    _ = (store.revision, store.jumpTo)
    context.coordinator.update(self)
  }
}

final class DiffCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
  private let scroll = NSScrollView()
  let table = DiffList()
  private var view: DiffTable?
  private(set) var rows: [DiffRow] = []
  private var built: Built?
  private var width: CGFloat = 0
  private var digits = 3
  private var heights: [Int: CGFloat] = [:]
  private var isReloading = false
  private var shownMatch: DiffMatch?

  private struct Built: Equatable {
    var store: ObjectIdentifier
    var revision: Int
    var split: Bool
    var wrap: Bool
    var comments: [LineAnchor: [String]]
    var commentText: [String: String]
    var hidden: Set<String>
  }

  func make() -> NSScrollView {
    let column = NSTableColumn(identifier: .init("diff"))
    column.resizingMask = []
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .plain
    table.intercellSpacing = .zero
    table.allowsMultipleSelection = true
    table.floatsGroupRows = true
    table.columnAutoresizingStyle = .noColumnAutoresizing
    table.backgroundColor = .clear
    table.dataSource = self
    table.delegate = self
    table.coordinator = self
    table.setAccessibilityLabel("Changes")
    let menu = NSMenu()
    menu.delegate = self
    table.menu = menu
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.contentView.postsBoundsChangedNotifications = true
    scroll.contentView.postsFrameChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
    return scroll
  }

  func update(_ next: DiffTable) {
    let previous = view
    view = next
    let key = Built(
      store: ObjectIdentifier(next.store), revision: next.store.revision, split: next.split, wrap: next.wrap, comments: next.comments,
      commentText: next.commentText, hidden: next.hidden)
    if key != built {
      let restoring = built?.store != key.store
      built = key
      rebuild(restoring: restoring)
    } else if previous?.query != next.query || previous?.match != next.match {
      redraw()
    }
    if next.match != shownMatch {
      shownMatch = next.match
      if let match = next.match { show(match) }
    }
    jump()
  }

  // MARK: Rows

  private func rebuild(restoring: Bool) {
    guard let view else { return }
    let store = view.store
    let anchor = restoring ? store.anchor : (topRow() ?? store.anchor)
    var next: [DiffRow] = []
    var most = 0
    let options = DiffRow.Options(split: view.split, canExpand: store.canExpand, showsPictures: store.showsPictures)
    for (number, file) in store.files.enumerated() where !view.hidden.contains(file.path) {
      next.append(DiffRow(kind: .file, file: number))
      guard !store.folded.contains(file.path) else { continue }
      next += DiffRow.rows(of: file, at: number, reveals: store.reveals[file.path] ?? [:], comments: view.comments, options: options)
      most = max(most, file.contents?.new.count ?? 0, file.patch.lines.last.map { max($0.oldAt, $0.newAt) } ?? 0)
    }
    let selected = table.selectedRowIndexes.compactMap { rows[safe: $0].map(identity) }
    rows = next
    digits = max(3, String(most).count)
    heights = [:]
    isReloading = true
    sizeColumn()
    table.reloadData()
    if !selected.isEmpty {
      let wanted = Set(selected)
      table.selectRowIndexes(IndexSet(rows.indices.filter { wanted.contains(identity(rows[$0])) }), byExtendingSelection: false)
    }
    if let anchor { scroll(to: anchor) }
    isReloading = false
  }

  /// What a row is, apart from where it stands, so it can be found again after the files change.
  private func identity(_ row: DiffRow) -> String {
    let path = view?.store.files[safe: row.file]?.path ?? ""
    let kind: String =
      switch row.kind {
      case .file: "file"
      case .note: "note"
      case .image: "picture"
      case .gap(let gap, _, _): "gap \(gap)"
      case .hunk(let header): header
      case .line: "line \(row.left?.line.old ?? -1) \(row.left?.line.new ?? -1) \(row.right?.line.new ?? -1)"
      case .comment(let id): id
      }
    return "\(path)\u{0}\(kind)"
  }

  /// The first row in view and how far it is scrolled past.
  private func topRow() -> (row: DiffRow, offset: Double)? {
    let visible = scroll.contentView.bounds
    guard visible.minY > 0 else { return nil }
    var index = table.row(at: NSPoint(x: 4, y: visible.minY + 1))
    // The header floating on top says nothing about where the lines are.
    if index >= 0, rows[safe: index]?.kind == .file { index = table.row(at: NSPoint(x: 4, y: visible.minY + 31)) }
    guard let row = rows[safe: index] else { return nil }
    return (row, visible.minY - table.rect(ofRow: index).minY)
  }

  private var anchorPaths: [String] = []

  private func scroll(to anchor: (row: DiffRow, offset: Double)) {
    let path = anchorPaths[safe: anchor.row.file] ?? view?.store.files[safe: anchor.row.file]?.path
    let number = view?.store.files.firstIndex { $0.path == path } ?? anchor.row.file
    let inFile = rows.indices.filter { rows[$0].file == number }
    let wanted = anchor.row
    let index =
      inFile.first { rows[$0].kind == wanted.kind && rows[$0].left?.line.new == wanted.left?.line.new && rows[$0].left?.line.old == wanted.left?.line.old }
      ?? inFile.first { (rows[$0].left?.line.newAt ?? rows[$0].right?.line.newAt ?? -1) >= (wanted.left?.line.newAt ?? wanted.right?.line.newAt ?? .max) }
      ?? inFile.first
    guard let index else { return }
    table.layoutSubtreeIfNeeded()
    let y = table.rect(ofRow: index).minY + anchor.offset
    scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: max(0, y)))
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  @objc private func scrolled() {
    guard !isReloading, let store = view?.store else { return }
    store.anchor = topRow()
    anchorPaths = store.files.map(\.path)
  }

  @objc private func resized() {
    let next = scroll.contentView.bounds.width
    guard abs(next - width) > 0.5 else { return }
    let anchor = topRow()
    isReloading = true
    sizeColumn()
    heights = [:]
    // At once: rows sliding to their new places while the panel is resized would overlap.
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0
      table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
    }
    redraw()
    if let anchor { scroll(to: anchor) }
    isReloading = false
  }

  private var wraps: Bool { view.map { $0.wrap || $0.split } ?? true }

  private func sizeColumn() {
    width = scroll.contentView.bounds.width
    var wide = width
    if !wraps, let files = view?.store.files {
      var longest = 0
      for file in files { for line in file.patch.lines { longest = max(longest, min(line.text.utf16.count, 5_000)) } }
      wide = max(width, textStart + CGFloat(longest + 4) * CodeStyle.width)
    }
    table.tableColumns[0].width = wide
    table.tableColumns[0].minWidth = 0
  }

  // MARK: Layout

  var numberWidth: CGFloat { CGFloat(digits) * 7 + 10 }
  /// Where code starts in a unified row: two numbers and a marker.
  var textStart: CGFloat { numberWidth * 2 + 18 }
  private var splitTextStart: CGFloat { numberWidth + 18 }

  private var columns: Int {
    guard wraps else { return 100_000 }
    let space = view?.split == true ? width / 2 - splitTextStart - 8 : width - textStart - 8
    return max(8, Int(space / CodeStyle.width))
  }

  private func visualLines(_ cell: DiffCell?) -> Int {
    guard let cell, wraps else { return 1 }
    return LineText.wrap(CodeStyle.shown(cell.line.text), columns: columns).count
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    let item = rows[row]
    switch item.kind {
    case .line:
      return CodeStyle.lineHeight * CGFloat(max(visualLines(item.left), visualLines(item.right)))
    case .file: return 30
    case .note: return 30
    case .image: return 220
    case .gap: return 24
    case .hunk: return 22
    case .comment(let id):
      let text = view?.commentText[id] ?? ""
      let box = (text as NSString).boundingRect(
        with: NSSize(width: max(100, width - 80), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
        attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)])
      return max(34, ceil(box.height) + 16)
    }
  }

  func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row].kind == .file }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[safe: row]?.kind == .line }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    let identifier = NSUserInterfaceItemIdentifier("row")
    let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? DiffRowBackground ?? DiffRowBackground()
    view.identifier = identifier
    return view
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let view, let item = rows[safe: row], let file = view.store.files[safe: item.file] else { return nil }
    if case .note = item.kind, file.state == .loading { view.store.want(file.path) }
    func make<Cell: NSView>(_ identifier: String, _ create: () -> Cell) -> Cell {
      let id = NSUserInterfaceItemIdentifier(identifier)
      let cell = tableView.makeView(withIdentifier: id, owner: nil) as? Cell ?? create()
      cell.identifier = id
      return cell
    }
    switch item.kind {
    case .line:
      let cell = make("line") { DiffLineCell() }
      cell.coordinator = self
      cell.show(item, split: view.split, columns: columns, path: file.path, query: view.query, match: view.match)
      return cell
    case .file:
      let cell = make("file") { DiffHeaderCell() }
      cell.show(file, isFolded: view.store.folded.contains(file.path), actions: view.actions)
      return cell
    case .image:
      let cell = make("picture") { DiffPictureCell() }
      cell.show(file.path, revision: view.store.revision, load: view.actions.picture)
      return cell
    case .note(let text, let retry):
      let cell = make("note") { DiffNoteCell() }
      cell.show(text, retry: retry ? { view.actions.retry(file.path) } : nil)
      return cell
    case .gap(let gap, let hidden, let context):
      let cell = make("gap") { DiffGapCell() }
      cell.show(gap: gap, hidden: hidden, context: context, isFirst: gap == 0, isLast: hidden == nil || gap == file.patch.hunks.count) {
        view.actions.expand(file.path, gap, $0)
      }
      return cell
    case .hunk(let header):
      let cell = make("hunk") { DiffNoteCell() }
      cell.show(header, retry: nil, isCode: true)
      return cell
    case .comment(let id):
      let cell = make("comment") { DiffCommentCell() }
      cell.show(view.commentText[id] ?? "", edit: { view.actions.editComment(id, $0, $0.bounds) }, remove: { view.actions.removeComment(id) })
      return cell
    }
  }

  private func redraw() {
    guard let view else { return }
    table.enumerateAvailableRowViews { rowView, row in
      guard rows.indices.contains(row), let cell = rowView.view(atColumn: 0) as? DiffLineCell, let file = view.store.files[safe: rows[row].file] else { return }
      cell.show(rows[row], split: view.split, columns: columns, path: file.path, query: view.query, match: view.match)
    }
  }

  // MARK: Jumping

  private func jump() {
    guard let store = view?.store, let path = store.jumpTo, let number = store.files.firstIndex(where: { $0.path == path }),
      let row = rows.firstIndex(where: { $0.file == number && $0.kind == .file })
    else { return }
    store.jumpTo = nil
    store.want(path)
    table.layoutSubtreeIfNeeded()
    scroll.contentView.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: row).minY))
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  private func show(_ match: DiffMatch) {
    guard let number = view?.store.files.firstIndex(where: { $0.path == match.path }),
      let row = rows.firstIndex(where: { row in
        row.file == number && [row.left, row.right].contains { $0?.line.old == match.old && $0?.line.new == match.new }
      })
    else { return }
    let rect = table.rect(ofRow: row)
    let visible = scroll.contentView.bounds
    if rect.minY < visible.minY + 30 || rect.maxY > visible.maxY {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, rect.midY - visible.height / 2)))
      scroll.reflectScrolledClipView(scroll.contentView)
    }
  }

  // MARK: Selection

  /// The lines of the selected rows, or of `row` alone, from the first file among them, in file order.
  func selection(around row: Int? = nil) -> (file: DiffFile, cells: [DiffCell], row: Int)? {
    var indexes = table.selectedRowIndexes
    if let row, !indexes.contains(row) { indexes = [row] }
    let picked = indexes.compactMap { rows[safe: $0] }.filter { $0.kind == .line }
    guard let number = picked.first?.file, let file = view?.store.files[safe: number], let last = indexes.last else { return nil }
    var cells: [DiffCell] = []
    for item in picked where item.file == number {
      for cell in [item.left, item.right].compactMap({ $0 }) where !cells.contains(cell) { cells.append(cell) }
    }
    cells.sort { a, b in
      (a.line.newAt, a.line.change == .delete ? 0 : 1, a.line.oldAt) < (b.line.newAt, b.line.change == .delete ? 0 : 1, b.line.oldAt)
    }
    return (file, cells, last)
  }

  func comment(at row: Int? = nil) {
    guard let view, let selection = selection(around: row) else { return NSSound.beep() }
    let target = row.map { table.selectedRowIndexes.contains($0) ? selection.row : $0 } ?? selection.row
    var rect = table.rect(ofRow: target)
    rect.origin.x = scroll.contentView.bounds.minX
    rect.size.width = min(200, scroll.contentView.bounds.width)
    table.scrollRowToVisible(target)
    view.actions.comment(selection.file, selection.cells, table, rect)
  }

  func copyLines() {
    let lines = table.selectedRowIndexes.compactMap { rows[safe: $0] }.flatMap { item -> [String] in
      guard item.kind == .line else { return [] }
      // In split view the new side is what one usually wants.
      return [(item.right ?? item.left)?.line.text].compactMap { $0 }
    }
    guard !lines.isEmpty else { return NSSound.beep() }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
  }

  func find(_ action: NSTextFinder.Action) { view?.actions.find(action) }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let row = table.clickedRow
    guard let view, let item = rows[safe: row], let file = view.store.files[safe: item.file] else { return }
    var line: Int?
    if item.kind == .line {
      line = (item.right ?? item.left)?.line.new
      menu.addItem(actionItem("Comment on Lines…") { [weak self] in self?.comment(at: row) })
      menu.addItem(actionItem("Copy Lines") { [weak self] in
        guard let self else { return }
        if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        copyLines()
      })
      menu.addItem(.separator())
    }
    for extra in view.actions.fileMenu(file.path, line) { menu.addItem(extra) }
  }
}

/// A menu item that runs a closure.
func actionItem(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
  let target = MenuTarget(run)
  let item = NSMenuItem(title: title, action: #selector(MenuTarget.fire), keyEquivalent: "")
  item.target = target
  // The item holds its target weakly.
  item.representedObject = target
  return item
}

private final class MenuTarget: NSObject {
  private let run: () -> Void
  init(_ run: @escaping () -> Void) { self.run = run }
  @objc func fire() { run() }
}

final class DiffList: NSTableView {
  weak var coordinator: DiffCoordinator?

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 36, 76: coordinator?.comment()
    case 53: deselectAll(nil)
    default: super.keyDown(with: event)
    }
  }

  @objc func copy(_ sender: Any?) { coordinator?.copyLines() }

  @objc override func performTextFinderAction(_ sender: Any?) {
    guard let tag = (sender as? NSMenuItem)?.tag, let action = NSTextFinder.Action(rawValue: tag) else { return }
    coordinator?.find(action)
  }
}

private final class DiffRowBackground: NSTableRowView {
  override func drawBackground(in dirtyRect: NSRect) {}
  override func drawSeparator(in dirtyRect: NSRect) {}
  override func drawSelection(in dirtyRect: NSRect) {
    NSColor.selectedContentBackgroundColor.withAlphaComponent(0.22).setFill()
    bounds.fill()
  }
  override var isEmphasized: Bool { get { false } set {} }
}

/// A line of code, drawn by hand so thousands scroll without cost.
private final class DiffLineCell: NSView {
  weak var coordinator: DiffCoordinator?
  private var row: DiffRow?
  private var split = false
  private var columns = 80
  private var path = ""
  private var query = ""
  private var match: DiffMatch?
  private var isHovered = false

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
  }

  required init?(coder: NSCoder) { nil }

  func show(_ row: DiffRow, split: Bool, columns: Int, path: String, query: String, match: DiffMatch?) {
    self.row = row
    self.split = split
    self.columns = columns
    self.path = path
    self.query = query
    self.match = match
    isHovered = false
    let spoken = [row.left, row.right].compactMap { $0 }.map { cell in
      let what = cell.line.change == .add ? "Added line" : cell.line.change == .delete ? "Removed line" : "Line"
      return "\(what) \(cell.line.new ?? cell.line.old ?? 0): \(cell.line.text)"
    }
    setAccessibilityLabel((spoken.count == 2 && row.left == row.right ? [spoken[0]] : spoken).joined(separator: ". "))
    needsDisplay = true
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    needsDisplay = true
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    needsDisplay = true
  }

  /// The button for a comment sits where the marker is.
  private var button: NSRect {
    let numbers = coordinator?.numberWidth ?? 30
    return NSRect(x: split ? numbers + 1 : numbers * 2 + 1, y: 1, width: 15, height: 15)
  }

  override func mouseDown(with event: NSEvent) {
    guard let coordinator, button.contains(convert(event.locationInWindow, from: nil)) else { return super.mouseDown(with: event) }
    coordinator.comment(at: coordinator.table.row(for: self))
  }

  override func draw(_ dirtyRect: NSRect) {
    CodeStyle.plainly(in: self, content)
  }

  private func content() {
    guard let row, let coordinator else { return }
    let numbers = coordinator.numberWidth
    if split {
      let half = floor(bounds.width / 2)
      for (cell, x, isOld) in [(row.left, CGFloat(0), true), (row.right, half, false)] {
        let area = NSRect(x: x, y: 0, width: half, height: bounds.height)
        guard let cell else {
          NSColor.quaternarySystemFill.setFill()
          area.fill()
          continue
        }
        tint(cell.line.change, in: area)
        number(isOld ? cell.line.old : cell.line.new, right: x + numbers - 4)
        marker(cell.line.change, at: x + numbers + 4)
        code(cell, at: x + numbers + 18, width: half - numbers - 18)
      }
      NSColor.separatorColor.setFill()
      NSRect(x: half - 0.5, y: 0, width: 1, height: bounds.height).fill()
    } else if let cell = row.left {
      tint(cell.line.change, in: bounds)
      number(cell.line.old, right: numbers - 4)
      number(cell.line.new, right: numbers * 2 - 4)
      marker(cell.line.change, at: numbers * 2 + 4)
      code(cell, at: coordinator.textStart, width: bounds.width - coordinator.textStart)
    }
    if isHovered, let image = NSImage(systemSymbolName: "plus.square.fill", accessibilityDescription: "Comment on line")?
      .withSymbolConfiguration(.init(pointSize: 13, weight: .regular).applying(.init(paletteColors: [.white, .controlAccentColor])))
    {
      image.draw(in: button, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
  }

  private func tint(_ change: PatchLine.Change, in area: NSRect) {
    guard change != .context else { return }
    (change == .add ? CodeStyle.added : CodeStyle.removed).setFill()
    area.fill(using: .sourceOver)
  }

  private func number(_ value: Int?, right: CGFloat) {
    guard let value else { return }
    let text = String(value) as NSString
    let attributes: [NSAttributedString.Key: Any] = [.font: CodeStyle.numberFont, .foregroundColor: NSColor.secondaryLabelColor]
    text.draw(at: NSPoint(x: right - text.size(withAttributes: attributes).width, y: 2), withAttributes: attributes)
  }

  private func marker(_ change: PatchLine.Change, at x: CGFloat) {
    guard change != .context else { return }
    (change == .add ? "+" : "−").draw(
      at: NSPoint(x: x, y: 1), withAttributes: [.font: CodeStyle.font, .foregroundColor: change == .add ? NSColor.systemGreen : .systemRed])
  }

  private func code(_ cell: DiffCell, at x: CGFloat, width: CGFloat) {
    let shown = CodeStyle.shown(cell.line.text)
    let text = CodeStyle.text(shown, cell.tokens)
    let length = text.length
    let words = cell.line.change == .add ? CodeStyle.addedWords : CodeStyle.removedWords
    for range in cell.words where range.upperBound <= length {
      text.addAttribute(.backgroundColor, value: words, range: NSRange(location: range.lowerBound, length: range.count))
    }
    if !query.isEmpty {
      let all = text.string as NSString
      var from = 0
      while from < all.length {
        let found = all.range(of: query, options: .caseInsensitive, range: NSRange(location: from, length: all.length - from))
        guard found.location != NSNotFound else { break }
        let isCurrent = match?.path == path && match?.old == cell.line.old && match?.new == cell.line.new && match?.range == found
        text.addAttribute(.backgroundColor, value: isCurrent ? CodeStyle.current : CodeStyle.found, range: found)
        if isCurrent { text.addAttribute(.foregroundColor, value: NSColor.black, range: found) }
        from = found.upperBound
      }
    }
    NSGraphicsContext.saveGraphicsState()
    NSRect(x: x, y: 0, width: width, height: bounds.height).clip()
    for (index, range) in LineText.wrap(shown, columns: columns).enumerated() {
      let part = text.attributedSubstring(from: NSRange(location: range.lowerBound, length: range.count))
      part.draw(
        with: NSRect(x: x, y: CGFloat(index) * CodeStyle.lineHeight + 12.5, width: 100_000, height: 0), options: [], context: nil)
    }
    NSGraphicsContext.restoreGraphicsState()
  }
}

private final class DiffHeaderCell: NSView {
  private let fold = NSButton(image: NSImage(), target: nil, action: nil)
  private let name = NSTextField(labelWithString: "")
  private let counts = NSTextField(labelWithString: "")
  private let open = NSButton(image: NSImage(systemSymbolName: "arrow.up.forward.square", accessibilityDescription: "Open File")!, target: nil, action: nil)
  private var onFold: () -> Void = {}
  private var onOpen: () -> Void = {}
  private let copy = NSButton(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy Path")!, target: nil, action: nil)
  private var onCopy: () -> Void = {}
  private var menuItems: () -> [NSMenuItem] = { [] }

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    // Lines pass under a header that stays at the top.
    let backdrop = NSVisualEffectView()
    backdrop.material = .headerView
    backdrop.blendingMode = .withinWindow
    backdrop.autoresizingMask = [.width, .height]
    addSubview(backdrop)
    for button in [fold, open, copy] {
      button.isBordered = false
      button.contentTintColor = .secondaryLabelColor
      button.target = self
      addSubview(button)
    }
    fold.action = #selector(folded)
    open.action = #selector(opened)
    open.toolTip = "Open File"
    copy.action = #selector(copied)
    copy.toolTip = "Copy Path"
    name.lineBreakMode = .byTruncatingHead
    name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    addSubview(name)
    addSubview(counts)
  }

  required init?(coder: NSCoder) { nil }

  func show(_ file: DiffFile, isFolded: Bool, actions: DiffActions) {
    fold.image = NSImage(systemSymbolName: isFolded ? "chevron.right" : "chevron.down", accessibilityDescription: isFolded ? "Unfold" : "Fold")
    fold.setAccessibilityLabel("\(isFolded ? "Unfold" : "Fold") \(file.path)")
    let title = file.patch.change == .renamed ? "\(file.patch.oldPath ?? "") → \(file.path)" : file.path
    name.stringValue = title
    name.toolTip = title
    let text = NSMutableAttributedString()
    func add(_ string: String, _ color: NSColor) {
      text.append(NSAttributedString(string: string, attributes: [.foregroundColor: color, .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)]))
    }
    switch file.patch.change {
    case .added: add("New  ", .secondaryLabelColor)
    case .deleted: add("Deleted  ", .secondaryLabelColor)
    case .renamed: add("Renamed  ", .secondaryLabelColor)
    case .modified: break
    }
    add("+\(file.additions.formatted())", .systemGreen)
    add(" −\(file.deletions.formatted())", .systemRed)
    counts.attributedStringValue = text
    let path = file.path
    onFold = { actions.toggleFold(path) }
    onOpen = { actions.openFile(path, nil) }
    onCopy = { actions.copyPath(path) }
    menuItems = { actions.fileMenu(path, nil) }
    open.isHidden = file.patch.change == .deleted
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let visible = bounds.width
    fold.frame = NSRect(x: 6, y: 6, width: 18, height: 18)
    open.frame = NSRect(x: visible - 26, y: 6, width: 18, height: 18)
    copy.frame = NSRect(x: visible - 48, y: 6, width: 18, height: 18)
    counts.sizeToFit()
    counts.frame.origin = NSPoint(x: visible - 54 - counts.frame.width, y: (30 - counts.frame.height) / 2)
    name.frame = NSRect(x: 28, y: 7, width: max(20, counts.frame.minX - 34), height: 17)
  }

  override func draw(_ dirtyRect: NSRect) {
    CodeStyle.plainly(in: self) {
      NSColor.separatorColor.setFill()
      NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
    }
  }

  /// As in T3, the name opens the file and the rest of the header folds it.
  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if !open.isHidden, nameArea.contains(point) { onOpen() } else { onFold() }
  }

  private var nameArea: NSRect { NSRect(x: name.frame.minX, y: 0, width: min(name.frame.width, name.intrinsicContentSize.width), height: bounds.height) }

  override func resetCursorRects() { if !open.isHidden { addCursorRect(nameArea, cursor: .pointingHand) } }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    menuItems().forEach(menu.addItem)
    return menu
  }

  @objc private func folded() { onFold() }
  @objc private func opened() { onOpen() }
  @objc private func copied() { onCopy() }
}

/// A changed picture, read when its row comes into view.
private final class DiffPictureCell: NSView {
  private let picture = NSImageView()
  private var shown = ""
  private var reading: Task<Void, Never>?

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    picture.imageScaling = .scaleProportionallyDown
    addSubview(picture)
  }

  required init?(coder: NSCoder) { nil }

  func show(_ path: String, revision: Int, load: @escaping (String) async -> NSImage?) {
    let key = "\(path) \(revision)"
    picture.setAccessibilityLabel(path)
    guard key != shown else { return }
    shown = key
    picture.image = nil
    reading?.cancel()
    reading = Task { [weak self] in
      let image = await load(path)
      guard !Task.isCancelled else { return }
      self?.picture.image = image ?? NSImage(systemSymbolName: "photo.badge.exclamationmark", accessibilityDescription: "Couldn’t read the picture")
    }
  }

  override func layout() {
    super.layout()
    picture.frame = bounds.insetBy(dx: 12, dy: 10)
  }
}

private final class DiffNoteCell: NSView {
  private let label = NSTextField(labelWithString: "")
  private let button = NSButton(title: "Try Again", target: nil, action: nil)
  private var retry: (() -> Void)?

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    label.lineBreakMode = .byTruncatingTail
    label.textColor = .secondaryLabelColor
    button.controlSize = .small
    button.bezelStyle = .push
    button.target = self
    button.action = #selector(tapped)
    addSubview(label)
    addSubview(button)
  }

  required init?(coder: NSCoder) { nil }

  func show(_ text: String, retry: (() -> Void)?, isCode: Bool = false) {
    label.stringValue = text
    label.toolTip = text
    label.font = isCode ? CodeStyle.numberFont : .systemFont(ofSize: NSFont.smallSystemFontSize)
    self.retry = retry
    button.isHidden = retry == nil
    needsLayout = true
  }

  override func layout() {
    super.layout()
    button.sizeToFit()
    button.frame.origin = NSPoint(x: bounds.width - button.frame.width - 8, y: (bounds.height - button.frame.height) / 2)
    label.frame = NSRect(x: 12, y: (bounds.height - 15) / 2, width: (retry == nil ? bounds.width : button.frame.minX) - 18, height: 15)
  }

  @objc private func tapped() { retry?() }
}

/// The unchanged lines between two changes, with buttons that unfold them.
private final class DiffGapCell: NSView {
  private let down = NSButton(image: NSImage(systemSymbolName: "arrow.down.to.line", accessibilityDescription: "Show lines below")!, target: nil, action: nil)
  private let up = NSButton(image: NSImage(systemSymbolName: "arrow.up.to.line", accessibilityDescription: "Show lines above")!, target: nil, action: nil)
  private let both = NSButton(image: NSImage(systemSymbolName: "arrow.up.and.down", accessibilityDescription: "Show these lines")!, target: nil, action: nil)
  private let all = NSButton(title: "", target: nil, action: nil)
  private var expand: (ChangesStore.Direction) -> Void = { _ in }

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    for button in [down, up, both, all] {
      button.isBordered = false
      button.target = self
      button.contentTintColor = .secondaryLabelColor
      button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      addSubview(button)
    }
    down.action = #selector(showDown)
    up.action = #selector(showUp)
    both.action = #selector(showAll)
    all.action = #selector(showAll)
    all.alignment = .left
    all.lineBreakMode = .byTruncatingTail
    down.toolTip = "Show 20 More Lines Below"
    up.toolTip = "Show 20 More Lines Above"
    all.toolTip = "Show All Unchanged Lines"
    both.toolTip = all.toolTip
  }

  required init?(coder: NSCoder) { nil }

  func show(gap: Int, hidden: Int?, context: String, isFirst: Bool, isLast: Bool, expand: @escaping (ChangesStore.Direction) -> Void) {
    self.expand = expand
    let count = hidden.map { $0 == 1 ? "1 unchanged line" : "\($0) unchanged lines" } ?? "More unchanged lines"
    all.title = context.isEmpty ? count : "\(count)  \(context)"
    let small = (hidden ?? .max) <= Reveal.step
    // Before the first change lines only grow upward from it, and after the last only downward.
    down.isHidden = isFirst || small
    up.isHidden = isLast || small
    // A short gap opens in one go.
    both.isHidden = !small
    needsLayout = true
  }

  override func layout() {
    super.layout()
    var x: CGFloat = 8
    for button in [down, up, both] where !button.isHidden {
      button.frame = NSRect(x: x, y: 3, width: 18, height: 18)
      x += 22
    }
    all.frame = NSRect(x: max(x, 52), y: 3, width: max(20, bounds.width - max(x, 52) - 8), height: 18)
  }

  override func draw(_ dirtyRect: NSRect) {
    CodeStyle.plainly(in: self) {
      NSColor.quaternarySystemFill.setFill()
      bounds.fill(using: .sourceOver)
    }
  }

  @objc private func showDown() { expand(.down) }
  @objc private func showUp() { expand(.up) }
  @objc private func showAll() { expand(.all) }
}

private final class DiffCommentCell: NSView {
  private let icon = NSImageView(image: NSImage(systemSymbolName: "text.bubble.fill", accessibilityDescription: "Comment")!)
  private let label = NSTextField(wrappingLabelWithString: "")
  private let remove = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove Comment")!, target: nil, action: nil)
  private var onEdit: (NSView) -> Void = { _ in }
  private var onRemove: () -> Void = {}

  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    icon.contentTintColor = .controlAccentColor
    remove.isBordered = false
    remove.contentTintColor = .tertiaryLabelColor
    remove.target = self
    remove.action = #selector(removed)
    remove.toolTip = "Remove Comment"
    label.toolTip = "Click to edit"
    addSubview(icon)
    addSubview(label)
    addSubview(remove)
  }

  required init?(coder: NSCoder) { nil }

  func show(_ text: String, edit: @escaping (NSView) -> Void, remove: @escaping () -> Void) {
    label.stringValue = text
    onEdit = edit
    onRemove = remove
    needsLayout = true
  }

  override func layout() {
    super.layout()
    icon.frame = NSRect(x: 16, y: 9, width: 16, height: 16)
    remove.frame = NSRect(x: bounds.width - 28, y: 8, width: 18, height: 18)
    label.frame = NSRect(x: 40, y: 8, width: max(100, bounds.width - 80), height: bounds.height - 16)
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
    bounds.fill(using: .sourceOver)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === label || hit === icon ? self : hit
  }

  override func mouseDown(with event: NSEvent) { onEdit(self) }

  @objc private func removed() { onRemove() }
}
