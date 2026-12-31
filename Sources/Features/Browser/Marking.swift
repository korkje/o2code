import AppKit
import O2Core
import Observation
import T3Kit
import WebKit

/// Pointing at elements and drawing regions on a page, with a note for the agent.
@Observable final class Marking {
  enum Tool: String, CaseIterable, Identifiable {
    case select, region
    var id: String { rawValue }
    var title: String { self == .select ? "Element" : "Region" }
    var symbol: String { self == .select ? "cursorarrow.rays" : "rectangle.dashed" }
  }

  var tool = Tool.select
  var comment = ""
  private(set) var picked = 0
  private(set) var regions = 0
  private(set) var isAttaching = false
  private(set) var failure: String?
  /// Goes up when the note should take the keyboard.
  private(set) var noteRequests = 0

  @ObservationIgnored private weak var tab: Tab?
  /// Calls run in the order they were made: the page must see the marking before the question.
  @ObservationIgnored private var last: Task<Void, Never>?

  var hasTargets: Bool { picked + regions > 0 }

  var summary: String {
    let plural = { (count: Int, noun: String) in "\(count) \(noun)\(count == 1 ? "" : "s")" }
    let parts = (picked > 0 ? [plural(picked, "element")] : []) + (regions > 0 ? [plural(regions, "region")] : [])
    return parts.isEmpty ? "Nothing marked yet" : parts.joined(separator: ", ")
  }

  init(_ tab: Tab) {
    self.tab = tab
    run("return true")
  }

  @discardableResult private func run(_ body: String, _ arguments: [String: Any] = [:]) -> Task<Void, Never> {
    let previous = last
    let task = Task {
      await previous?.value
      guard let view = tab?.view else { return }
      let answer = try? await view.callAsyncJavaScript(PageScript.pick + body, arguments: arguments, contentWorld: PageScript.world)
      if let state = answer as? [String: Any], let picked = state["picked"] as? Int, let regions = state["regions"] as? Int {
        self.picked = picked
        self.regions = regions
      }
    }
    last = task
    return task
  }

  /// A point of the view in the page's own measure.
  private func page(_ point: CGPoint) -> CGPoint {
    let zoom = tab?.view?.pageZoom ?? 1
    return CGPoint(x: point.x / zoom, y: point.y / zoom)
  }

  func hover(_ point: CGPoint?) {
    let point = point.map(page) ?? CGPoint(x: -1, y: -1)
    run("return o2.hover(x, y)", ["x": point.x, "y": point.y])
  }

  func click(_ point: CGPoint, adding: Bool) {
    let point = page(point)
    failure = nil
    run("return o2.click(x, y, adding)", ["x": point.x, "y": point.y, "adding": adding])
  }

  func region(from start: CGPoint, to end: CGPoint) {
    let start = page(start), end = page(end)
    failure = nil
    run("return o2.region(x1, y1, x2, y2)", ["x1": start.x, "y1": start.y, "x2": end.x, "y2": end.y])
  }

  func walk(_ direction: String) { run("return o2.walk(direction)", ["direction": direction]) }
  func choose(adding: Bool) { run("return o2.choose(adding)", ["adding": adding]) }
  func focusNote() { noteRequests += 1 }

  func end() { run("return o2.end()") }

  /// Sends what is marked, and a picture of it, to the message.
  func attach(to model: AppModel) async {
    guard let tab, !isAttaching else { return }
    await last?.value
    guard hasTargets || !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      failure = "Click something on the page, drag a region, or write a note."
      return
    }
    isAttaching = true
    defer { isAttaching = false }
    guard let view = tab.view,
      let found = try? await view.callAsyncJavaScript(PageScript.pick + "return o2.describe()", contentWorld: PageScript.world) as? [String: Any]
    else {
      failure = "The page couldn’t be read."
      return
    }
    let components = try? await view.callAsyncJavaScript(PageScript.components, contentWorld: .page) as? [String: Any]
    let pageURL = tab.url ?? found["url"] as? String ?? ""
    let title = (found["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let raw = found["elements"] as? [[String: Any]] ?? []
    let elements: [(id: String, element: JSON)] = raw.enumerated().compactMap { index, raw in
      let extra = components?[String(index)] as? [String: Any] ?? [:]
      let all = raw.merging(extra) { $1 }
      return Annotation.element(all, pageURL: pageURL, pageTitle: title).map { (raw["id"] as? String ?? "el_\(index + 1)", $0) }
    }
    let regions = (found["regions"] as? [[String: Any]] ?? []).compactMap(Self.rect)
    let target = Annotation.Target(comment: comment, pageURL: pageURL, pageTitle: title, elements: elements, regions: regions.count)

    let id = UUID().uuidString.lowercased()
    var screenshot: String?
    do {
      let crop = Self.crop(
        raw.compactMap { ($0["rect"] as? [String: Any]).flatMap(Self.rect) } + regions, zoom: view.pageZoom, in: view.bounds.size)
      let png = try await tab.picture(of: crop)
      try await Pictures.attach(png, named: "preview-annotation-\(id)", id: "image_\(id)", to: model, on: tab.server)
      screenshot = id
    } catch {
      tab.notice = "The annotation was kept without the screenshot. \(error.localizedDescription)"
    }
    model.attach(Annotation.context(id: id, of: target, screenshot: screenshot))
    tab.endMarking()
  }

  private static func rect(_ value: [String: Any]) -> CGRect? {
    guard let x = value["x"] as? Double, let y = value["y"] as? Double, let width = value["width"] as? Double,
      let height = value["height"] as? Double
    else { return nil }
    return CGRect(x: x, y: y, width: width, height: height)
  }

  /// The marked things with T3's 20 pixels around them, in the view's points. Nil for the whole page.
  static func crop(_ rects: [CGRect], zoom: Double, in size: CGSize) -> CGRect? {
    guard let first = rects.first else { return nil }
    let union = rects.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -20, dy: -20)
    let scaled = CGRect(x: union.minX * zoom, y: union.minY * zoom, width: union.width * zoom, height: union.height * zoom)
    let clipped = scaled.intersection(CGRect(origin: .zero, size: size)).integral
    return clipped.width >= 1 && clipped.height >= 1 ? clipped : nil
  }
}

/// Lies over the page while picking, so the pointer marks things instead of using them.
final class PickOverlay: NSView {
  var tab: Tab?
  var model: AppModel?
  private var start: CGPoint?
  private var drawn: CGRect?
  private let band = CAShapeLayer()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    band.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
    band.strokeColor = NSColor.controlAccentColor.cgColor
    band.lineDashPattern = [5, 3]
    layer?.addSublayer(band)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Page marking. Arrow keys move between elements, Space marks one.")
  }

  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  override func updateTrackingAreas() {
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
  }

  override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

  private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

  override func mouseMoved(with event: NSEvent) { if tab?.marking?.tool == .select { tab?.marking?.hover(point(event)) } }
  override func mouseExited(with event: NSEvent) { tab?.marking?.hover(nil) }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    start = point(event)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start else { return }
    let end = point(event)
    drawn = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    // A drag in the element tool marks a region too, once it is clearly not a click.
    if tab?.marking?.tool == .region || max(drawn!.width, drawn!.height) > 6 { band.path = CGPath(rect: drawn!, transform: nil) }
  }

  override func mouseUp(with event: NSEvent) {
    defer {
      start = nil
      drawn = nil
      band.path = nil
    }
    guard let picker = tab?.marking, let start else { return }
    let end = point(event)
    if max(abs(end.x - start.x), abs(end.y - start.y)) > 6 {
      picker.region(from: start, to: end)
    } else if picker.tool == .select {
      picker.click(end, adding: event.modifierFlags.contains(.shift))
    }
    picker.focusNote()
  }

  override func scrollWheel(with event: NSEvent) { tab?.view?.scrollWheel(with: event) }

  override func keyDown(with event: NSEvent) {
    guard let tab, let picker = tab.marking else { return super.keyDown(with: event) }
    switch event.keyCode {
    case 126: picker.walk("up")
    case 125: picker.walk("down")
    case 123: picker.walk("left")
    case 124: picker.walk("right")
    case 49: picker.choose(adding: event.modifierFlags.contains(.shift))
    case 53: tab.endMarking()
    case 36, 76: if let model { Task { await picker.attach(to: model) } }
    case 48: picker.focusNote()
    default: super.keyDown(with: event)
    }
  }
}
