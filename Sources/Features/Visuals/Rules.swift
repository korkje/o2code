import Foundation
import T3Kit

/// The rules for pages an agent shows in a thread (T3's packages/shared/src/htmlRender.ts).
nonisolated enum Render {
  static let minHeight = 80.0
  static let maxHeight = 2000.0
  /// A frame fits its live page up to this height, which only stops a page that grows with it.
  static let maxFitHeight = 20_000.0
  static let maxTitle = 200
  /// The reply column the server measures pages for.
  static let column = 728
  private static let maxMeasured = 24

  /// Only T3's own `html_render` makes a page, so another tool can't pass its output off as one.
  /// A port of T3's name rules; `execute` is OpenCode's Code Mode running it.
  static func isRenderTool(_ name: String) -> Bool {
    if name == "execute" { return true }
    let label = name.replacing(/(?i)\s+(complete|completed)\s*$/, with: "").trimmingCharacters(in: .whitespaces)
    if let match = label.wholeMatch(of: /(?i)mcp__(.+?)__(.+)/) {
      return ["t3-code", "t3_code", "t3code", "t3-code-direct", "t3_code_direct"].contains(match.1.lowercased()) && match.2 == "html_render"
    }
    if let match = label.wholeMatch(of: /(?i)(t3[-_]code[-_]direct|t3-code|t3_code|t3code)([.:\/]|\s*·\s*)(.+)/) { return match.3 == "html_render" }
    if let match = label.wholeMatch(of: /(?i)(mcp[-_]{1,2})?t3[-_ ]?code(__|[-_.:\/ ])(.+)/), match.3 == "html_render" { return true }
    // OpenCode 2's thread prefixes can contain underscores.
    return label == "html_render" || label.lowercased().hasPrefix("t3-code-") && label.hasSuffix("_html_render")
  }

  struct Sample: Equatable, Sendable {
    var width: Int
    var height: Double
  }

  struct Reference: Equatable, Sendable {
    var attachmentId: String
    var title: String
    var height: Double
    var heights: [Sample] = []

    init(attachmentId: String, title: String, height: Double, heights: [Sample] = []) {
      self.attachmentId = attachmentId
      self.title = title
      self.height = height
      self.heights = heights
    }

    init?(_ json: JSON?) {
      guard let id = json?["attachmentId"]?.string, !id.isEmpty, id.utf16.count <= 256, let title = json?["title"]?.string,
        let height = json?["height"]?.number, height.isFinite
      else { return nil }
      attachmentId = id
      let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Render.maxTitle))
      self.title = trimmed.isEmpty ? "HTML" : trimmed
      self.height = Render.clamp(height)
      heights = Render.measured(json?["heights"])
    }
  }

  /// All or nothing: a list with one bad entry is not used.
  private static func measured(_ json: JSON?) -> [Sample] {
    guard let list = json?.array, !list.isEmpty, list.count <= maxMeasured else { return [] }
    let samples = list.compactMap { entry -> Sample? in
      guard let pair = entry.array, pair.count == 2, let width = pair[0].number, width == width.rounded(), width >= 1, width <= 10_000,
        let height = pair[1].number, height.isFinite
      else { return nil }
      return Sample(width: Int(width), height: clampFit(height.rounded()))
    }
    return samples.count == list.count ? samples.sorted { $0.width < $1.width } : []
  }

  static func clamp(_ height: Double) -> Double { min(maxHeight, max(minHeight, height.rounded())) }

  static func clampFit(_ height: Double) -> Double { min(maxFitHeight, max(minHeight, height.rounded(.up))) }

  /// The taller neighbouring measurement, because a breakpoint can fall either way.
  private static func height(in samples: [Sample], at width: Double) -> Double {
    guard let above = samples.firstIndex(where: { Double($0.width) >= width }) else { return samples[samples.count - 1].height }
    let low = Double(samples[above].width) == width ? above : max(0, above - 1)
    return max(samples[low].height, samples[above].height)
  }

  static func frameHeight(_ reference: Reference, width: Double) -> Double {
    guard !reference.heights.isEmpty else { return clamp(reference.height) }
    let cap = height(in: reference.heights, at: Double(column)) > reference.height ? reference.height : maxHeight
    return clamp(min(cap, height(in: reference.heights, at: width)))
  }

  /// A fitted frame starts at the nearest sampled width until the page reports its own size.
  static func fitHeight(_ reference: Reference, width: Double, content: Double? = nil) -> Double {
    if let content { return clampFit(content) }
    let samples = reference.heights
    guard let first = samples.first, let last = samples.last, width >= Double(first.width), width <= Double(last.width) else {
      return frameHeight(reference, width: width)
    }
    var nearest = first
    for sample in samples where abs(Double(sample.width) - width) < abs(Double(nearest.width) - width) { nearest = sample }
    return clampFit(nearest.height)
  }

  static func fileName(_ title: String) -> String {
    let cleaned = title.replacing(/[\\\/:*?"<>|\p{Cc}]+/, with: " ").replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
    let name = String(cleaned.prefix(120)).trimmingCharacters(in: .whitespaces)
    return (name.isEmpty ? "Page" : name) + ".html"
  }

  /// A page sized from its frame can chase it forever. Once its height has turned back and forth
  /// within a second, the frame keeps the taller of the last two.
  struct HeightFollower {
    private var previous: Double?
    private var direction = 0.0
    private var flips: [Double] = []
    private var held: Double?

    /// `now` is in milliseconds.
    mutating func follow(_ reported: Double, now: Double) -> Double {
      if let held { return held }
      let height = Render.clampFit(reported)
      let next = previous.map { height > $0 ? 1.0 : height < $0 ? -1 : 0 } ?? 0
      if next != 0, next == -direction {
        flips = flips.filter { now - $0 < 1000 } + [now]
        if flips.count >= 4 { held = max(height, previous ?? height) }
      }
      if next != 0 { direction = next }
      previous = height
      return held ?? height
    }
  }

  // MARK: Messages from a page

  private static func params(_ message: JSON, _ method: String) -> JSON? {
    guard message["jsonrpc"]?.string == "2.0", message["method"]?.string == method, let params = message["params"], params.object != nil else { return nil }
    return params
  }

  static func contentSize(_ message: JSON) -> (height: Double, width: Int?)? {
    guard let params = params(message, "ui/notifications/size-changed"), let height = params["height"]?.number, height.isFinite, height > 0 else { return nil }
    let width = params["width"]?.number.flatMap { $0 > 0 ? Int(exactly: $0) : nil }
    return (height, width)
  }

  struct Link: Equatable {
    var id: JSON
    var url: String
    var metaKey = false
    var ctrlKey = false
  }

  static func link(_ message: JSON) -> Link? {
    guard let params = params(message, "ui/open-link"), let id = message["id"], id.string != nil || id.number != nil,
      let url = params["url"]?.string, url.prefixMatch(of: /(?i)https?:\/\//) != nil
    else { return nil }
    return Link(id: id, url: url, metaKey: params["metaKey"]?.bool == true, ctrlKey: params["ctrlKey"]?.bool == true)
  }

  struct Image: Equatable {
    var src: String
    var name: String
  }

  private static let genericTypes: Set = ["", "application/octet-stream", "binary/octet-stream"]

  private static func isImage(_ src: String) -> Bool {
    if src.prefixMatch(of: /(?i)https?:\/\//) != nil { return true }
    guard src.prefixMatch(of: /(?i)data:/) != nil, let end = src.firstIndex(where: { $0 == ";" || $0 == "," }) else { return false }
    let type = src[src.index(src.startIndex, offsetBy: 5)..<end].trimmingCharacters(in: .whitespaces).lowercased()
    // Browsers look at the bytes of an untyped data URL, so the page showed it.
    return type.hasPrefix("image/") || genericTypes.contains(type)
  }

  private static func image(_ src: JSON?, _ name: JSON?) -> Image? {
    guard let src = src?.string, isImage(src) else { return nil }
    // The page sends any alt text; the label never ends inside a character.
    var label = ""
    for character in (name?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) {
      if label.utf16.count + String(character).utf16.count > maxTitle { break }
      label.append(character)
    }
    return Image(src: src, name: label.isEmpty ? "Image" : label)
  }

  /// The clicked picture among the page's others.
  static func images(_ message: JSON) -> (images: [Image], index: Int)? {
    guard let params = params(message, "t3/notifications/open-image"), let clicked = image(params["src"], params["name"]) else { return nil }
    var gallery: [Image] = []
    var at: Int?
    for (position, entry) in (params["images"]?.array ?? []).enumerated() {
      guard let found = image(entry["src"], entry["name"]) else { continue }
      if Double(position) == params["index"]?.number { at = gallery.count }
      gallery.append(found)
    }
    if let at, gallery[at].src == clicked.src { return (gallery, at) }
    return ([clicked], 0)
  }

  static func isEscape(_ message: JSON) -> Bool { params(message, "t3/notifications/keydown")?["key"]?.string == "Escape" }
}
