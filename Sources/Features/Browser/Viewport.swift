import Foundation

/// A size for the page apart from the panel's own. No viewport means it fills the panel.
/// Limits and devices are T3's (packages/contracts/src/preview.ts, previewViewport.ts).
struct Viewport: Hashable, Codable {
  static let sides = 240...3840
  static let maxArea = 3840 * 2160

  private(set) var width: Int
  private(set) var height: Int
  /// The device this came from, while its size is unchanged.
  var device: String?

  init(width: Int, height: Int, device: String? = nil) {
    let side = { min(max($0, Self.sides.lowerBound), Self.sides.upperBound) }
    self.width = side(width)
    self.height = side(height)
    self.device = device
    if self.width * self.height > Self.maxArea { self.height = max(Self.maxArea / self.width, Self.sides.lowerBound) }
  }

  var rotated: Viewport { Viewport(width: height, height: width, device: device) }

  struct Device: Identifiable {
    let id: String
    let name: String
    let width: Int
    let height: Int
    var isTablet = false
    var viewport: Viewport { Viewport(width: width, height: height, device: id) }
  }

  static let devices: [Device] = [
    Device(id: "iphone-se", name: "iPhone SE", width: 375, height: 667),
    Device(id: "iphone-xr", name: "iPhone XR", width: 414, height: 896),
    Device(id: "iphone-12-pro", name: "iPhone 12 Pro", width: 390, height: 844),
    Device(id: "iphone-14-pro-max", name: "iPhone 14 Pro Max", width: 430, height: 932),
    Device(id: "pixel-7", name: "Pixel 7", width: 412, height: 915),
    Device(id: "samsung-galaxy-s8-plus", name: "Samsung Galaxy S8+", width: 360, height: 740),
    Device(id: "samsung-galaxy-s20-ultra", name: "Samsung Galaxy S20 Ultra", width: 412, height: 915),
    Device(id: "ipad-mini", name: "iPad Mini", width: 768, height: 1024, isTablet: true),
    Device(id: "ipad-air", name: "iPad Air", width: 820, height: 1180, isTablet: true),
    Device(id: "ipad-pro", name: "iPad Pro", width: 1024, height: 1366, isTablet: true),
    Device(id: "surface-pro-7", name: "Surface Pro 7", width: 912, height: 1368, isTablet: true),
    Device(id: "surface-duo", name: "Surface Duo", width: 540, height: 720),
    Device(id: "galaxy-z-fold-5", name: "Galaxy Z Fold 5", width: 344, height: 882),
    Device(id: "asus-zenbook-fold", name: "Asus Zenbook Fold", width: 853, height: 1280, isTablet: true),
    Device(id: "samsung-galaxy-a51-71", name: "Samsung Galaxy A51/71", width: 412, height: 914),
    Device(id: "nest-hub", name: "Nest Hub", width: 1024, height: 600, isTablet: true),
    Device(id: "nest-hub-max", name: "Nest Hub Max", width: 1280, height: 800, isTablet: true),
  ]

  static let zooms: [Double] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5]

  static func zoom(_ zoom: Double, by steps: Int) -> Double {
    if steps > 0 { return zooms.first { $0 > zoom + 0.001 } ?? zooms.last! }
    return zooms.last { $0 < zoom - 0.001 } ?? zooms.first!
  }

  /// Where the page view goes and how far it is zoomed. A size of its own is shown at that size
  /// times the zoom, shrunk when the panel is smaller, so the page still lays out at its width.
  static func layout(_ viewport: Viewport?, zoom: Double, in area: CGSize) -> (frame: CGRect, pageZoom: Double) {
    guard let viewport else { return (CGRect(origin: .zero, size: area), zoom) }
    let width = Double(viewport.width) * zoom, height = Double(viewport.height) * zoom
    let scale = max(min(1, area.width / width, area.height / height), 0.05)
    // WebKit lays out from whole points, so the zoom is taken from the rounded width and not the other way round.
    let shown = (width * scale).rounded(.down)
    let pageZoom = shown / Double(viewport.width)
    let size = CGSize(width: shown, height: (Double(viewport.height) * pageZoom).rounded())
    let origin = CGPoint(x: max((area.width - size.width) / 2, 0).rounded(), y: max((area.height - size.height) / 2, 0).rounded())
    return (CGRect(origin: origin, size: size), pageZoom)
  }
}
