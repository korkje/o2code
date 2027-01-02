import AppKit
import O2Core

/// Where the pointer is in the window, for tests, which have none.
enum LiveDragTest { static var pointer: NSPoint? }

private final class Waker: NSObject { @objc func wake() {} }

/// Makes a drag in the thread list live, as in T3: the row itself follows the pointer, the others make
/// room where it would land, and it glides into place from where it was let go.
///
/// The system's own drag goes on underneath, since a thread can also be dropped on a message. This only
/// moves the drawn rows. The list keeps them where they belong, and every step here tells how far each
/// one is drawn from there. So when the order changes, rows go on from where they were seen.
@Observable final class LiveDrag<ID: Hashable> {
  /// What the list tells about its rows when a drag starts or the rows change.
  struct Rules {
    var ids: [ID] = []
    /// Whether the dragged row may land before the row with this index.
    var allows: (Int) -> Bool = { _ in false }
    /// Whether the row with this index takes it in, as a folded group does.
    var takes: (Int) -> Bool = { _ in false }
  }

  /// From picking up a row until all are in place.
  private(set) var isActive = false
  /// The heading that takes the row if it is let go now.
  private(set) var into: ID?
  @ObservationIgnored weak var table: NSTableView?
  @ObservationIgnored var pretendedPointer: NSPoint? { LiveDragTest.pointer }

  @ObservationIgnored private var rules = Rules()
  @ObservationIgnored private var carried: [ID] = []
  @ObservationIgnored private var isHeld = false
  @ObservationIgnored private var releasedAt: ContinuousClock.Instant?
  /// Between the pointer and the top of the row it holds, and where that was in the list.
  @ObservationIgnored private var grip = 0.0
  @ObservationIgnored private var origin = 0.0
  @ObservationIgnored private var place: Slots.Place?
  /// Let go, until the list has the row in its new place: what it goes before, or the heading it goes into.
  @ObservationIgnored private var landing: (ids: [ID], at: ID?, isInto: Bool, since: ContinuousClock.Instant)?

  /// Where the list has each row, and how far from there it is drawn.
  @ObservationIgnored private var bases: [ID: Double] = [:]
  @ObservationIgnored private var offsets: [ID: Double] = [:]
  @ObservationIgnored private var scrolled = 0.0
  @ObservationIgnored private var moved: Set<NSTableRowView> = []
  @ObservationIgnored private var steppedAt = ContinuousClock.now
  @ObservationIgnored private var observer: CFRunLoopObserver?
  @ObservationIgnored private var link: CADisplayLink?
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var plates: [NSView] = []

  func tell(_ rules: Rules) { self.rules = rules }

  /// Picks up a row, and those that come along with it.
  func start(_ ids: [ID]) {
    guard let table, let first = ids.first, let index = rules.ids.firstIndex(of: first), table.numberOfRows == rules.ids.count else { return }
    finish()
    carried = ids
    origin = table.rect(ofRow: index).minY
    grip = pointer(in: table).y - origin
    (isHeld, releasedAt, place, landing) = (true, nil, nil, nil)
    plates = ids.map { _ in NSView() }
    (bases, offsets) = ([:], [:])
    scrolled = table.visibleRect.minY
    steppedAt = .now
    run()
    isActive = true
  }

  /// Lets go of the row. Returns where it goes: nil when that is where it came from.
  func drop() -> Slots.Place? {
    guard isHeld else { return nil }
    let place = place
    land()
    guard let place, let first = carried.first, let index = rules.ids.firstIndex(of: first), place != .before(index) else { return nil }
    landing = switch place {
    case .before(let index): (rules.ids, rules.ids.indices.contains(index) ? rules.ids[index] : nil, false, .now)
    case .into(let index): (rules.ids, rules.ids[index], true, .now)
    }
    return place
  }

  private func land() {
    isHeld = false
    if into != nil { into = nil }
  }

  // MARK: Each frame

  /// Steps come after the list is laid out and before the screen shows it, so a new order is never
  /// seen without them. The link only wakes the run loop.
  private func run() {
    observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.step() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    if AppModel.isStudio {
      let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in }
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    } else {
      link = table?.displayLink(target: Waker(), selector: #selector(Waker.wake))
      link?.add(to: .main, forMode: .common)
    }
  }

  private func finish() {
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    link?.invalidate()
    timer?.invalidate()
    (observer, link, timer) = (nil, nil, nil)
    for view in moved { rest(view) }
    moved = []
    for plate in plates { plate.removeFromSuperview() }
    plates = []
    (isHeld, landing) = (false, nil)
    if into != nil { into = nil }
    if isActive { isActive = false }
  }

  private func rest(_ view: NSTableRowView) {
    view.layer?.transform = CATransform3DIdentity
    view.layer?.zPosition = 0
  }

  private func pointer(in table: NSTableView) -> NSPoint {
    let point = pretendedPointer ?? table.window?.convertPoint(fromScreen: NSEvent.mouseLocation) ?? .zero
    return table.convert(point, from: nil)
  }

  private func step() {
    guard let table, table.window != nil else { return finish() }
    let ids = rules.ids
    // The list has not caught up with a change yet.
    guard table.numberOfRows == ids.count, !ids.isEmpty else { return }
    let now = ContinuousClock.now
    let passed = min(0.05, (now - steppedAt) / .seconds(1))
    guard passed > 0.002 else { return }
    steppedAt = now

    let rects = ids.indices.map { table.rect(ofRow: $0) }
    let top = table.visibleRect.minY
    var next: [ID: Double] = [:]
    for (index, id) in ids.enumerated() { next[id] = rects[index].minY }
    if next != bases {
      // Rows go on from where they were seen.
      for (id, base) in next { if let old = bases[id] { offsets[id, default: 0] += old - base + (top - scrolled) } }
      offsets = offsets.filter { next[$0.key] != nil }
      bases = next
    }
    scrolled = top

    var goals = [Double](repeating: 0, count: ids.count)
    var held: Range<Int>?
    if isHeld {
      if pretendedPointer == nil, NSEvent.pressedMouseButtons & 1 == 0 {
        // The drop comes right after the button. Without one, the row goes back.
        if releasedAt == nil { releasedAt = now }
        if let releasedAt, now - releasedAt > .milliseconds(150) { land() }
      }
      if isHeld, let first = carried.first.flatMap(ids.firstIndex) {
        var end = first + 1
        while end < ids.count, carried.contains(ids[end]) { end += 1 }
        held = first..<end
      }
    }
    if let held {
      let slots = Slots(heights: heights(rects), block: held)
      let point = pointer(in: table)
      let isOver = (-40...table.bounds.width + 40).contains(point.x)
      if releasedAt == nil {
        let seen = min(max(0, point.y - grip), max(0, table.bounds.height - slots.blockHeight))
        // Places to drop that appeared above have pushed the row's own place down. Near where it was
        // picked up, that place still counts as the nearest.
        let pushed = rects[held.lowerBound].minY - origin
        let near = pushed == 0 ? 0 : pushed * max(0, 1 - abs(seen - origin) / (2 * abs(pushed)))
        let next = isOver ? slots.nearest(to: seen + near - rects[0].minY, allows: rules.allows, takes: rules.takes) : slots.home
        if next != place { place = next }
        let taker: ID? = if case .into(let index) = next { ids[index] } else { nil }
        if into != taker { into = taker }
        for index in held { goals[index] = isOver ? seen - rects[held.lowerBound].minY : 0 }
        // Held, it is where the pointer is and not on its way there.
        if isOver { for index in held { offsets[ids[index]] = goals[index] } }
      } else {
        for index in held { goals[index] = offsets[ids[index]] ?? 0 }
      }
      for (index, shift) in slots.shifts(for: place ?? slots.home).enumerated() where !held.contains(index) { goals[index] = shift }
    }

    if let place = placeToCome(ids, now), let first = carried.first.flatMap(ids.firstIndex) {
      let end = ids[first...].firstIndex { !carried.contains($0) } ?? ids.count
      let slots = Slots(heights: heights(rects), block: first..<end)
      for (index, shift) in slots.shifts(for: place).enumerated() { goals[index] = shift }
      for index in first..<end { goals[index] = slots.top(of: place) + rects[0].minY - rects[first].minY }
    }

    let part = Motion.isReduced ? 1 : 1 - exp(-passed / 0.045)
    var isStill = held == nil && landing == nil
    if !isHeld { for plate in plates { plate.alphaValue *= 1 - part } }
    for (index, id) in ids.enumerated() {
      let offset = offsets[id] ?? 0
      var new = offset + (goals[index] - offset) * part
      if abs(new - goals[index]) < 0.3 { new = goals[index] } else { isStill = false }
      offsets[id] = new
    }
    draw(table, ids, rects)
    if isStill { finish() }
  }

  private func heights(_ rects: [NSRect]) -> [Double] {
    rects.indices.map { ($0 + 1 < rects.count ? rects[$0 + 1].minY : rects[$0].maxY) - rects[$0].minY }
  }

  /// The server answers a moment after the drop. Until then the rows stay as if it had.
  private func placeToCome(_ ids: [ID], _ now: ContinuousClock.Instant) -> Slots.Place? {
    guard let landing else { return nil }
    let (old, new) = (Set(landing.ids), Set(ids))
    let isSame = landing.ids.filter(new.contains) == ids.filter(old.contains) && carried.allSatisfy(new.contains)
    let index = landing.at.map(ids.firstIndex) ?? ids.count
    guard isSame, let index, now - landing.since < .milliseconds(700) else {
      self.landing = nil
      return nil
    }
    return landing.isInto ? .into(index) : .before(index)
  }

  private func draw(_ table: NSTableView, _ ids: [ID], _ rects: [NSRect]) {
    // The line that the system shows between rows says less than the room does.
    if table.draggingDestinationFeedbackStyle != .none { table.draggingDestinationFeedbackStyle = .none }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    var seen: Set<NSTableRowView> = []
    let visible = table.visibleRect.insetBy(dx: 0, dy: -600)
    for (index, id) in ids.enumerated() where rects[index].intersects(visible) || carried.contains(id) {
      guard let view = table.rowView(atRow: index, makeIfNecessary: false), let layer = view.layer else { continue }
      seen.insert(view)
      layer.transform = CATransform3DMakeTranslation(0, offsets[id] ?? 0, 0)
      let part = carried.firstIndex(of: id)
      layer.zPosition = part == nil ? 0 : 1
      if let part { lift(view, part: part) }
    }
    for view in moved.subtracting(seen) { rest(view) }
    moved = seen
    CATransaction.commit()
    CATransaction.flush()
  }

  /// A plate behind the rows that are held, so that others pass under them. A row cuts off what is
  /// outside it, so each has its own part.
  private func lift(_ view: NSTableRowView, part index: Int) {
    guard plates.indices.contains(index) else { return }
    let plate = plates[index]
    if plate.superview !== view { view.addSubview(plate, positioned: .below, relativeTo: view.subviews.first) }
    plate.frame = view.bounds.insetBy(dx: 10, dy: 0)
    plate.wantsLayer = true
    view.effectiveAppearance.performAsCurrentDrawingAppearance {
      plate.layer?.backgroundColor = NSColor.unemphasizedSelectedContentBackgroundColor.cgColor
    }
    plate.layer?.cornerRadius = 8
    plate.layer?.cornerCurve = .continuous
    var corners: CACornerMask = []
    // The plate is not flipped as its row is, so its top is where y is greatest.
    if index == 0 { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
    if index == plates.count - 1 { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
    plate.layer?.maskedCorners = corners
  }
}
