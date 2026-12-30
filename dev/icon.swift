// Draws dev/AppIcon.icns: swift dev/icon.swift
import AppKit

let folder = URL(filePath: CommandLine.arguments[0]).deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appending(path: "o2code-\(ProcessInfo.processInfo.processIdentifier).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func outline(_ text: String, font: NSFont) -> NSBezierPath {
  let path = NSBezierPath()
  var x = 0.0
  for character in text {
    var unit = Array(String(character).utf16)
    var glyph = CGGlyph()
    CTFontGetGlyphsForCharacters(font, &unit, &glyph, 1)
    path.move(to: NSPoint(x: x, y: 0))
    path.append(withCGGlyph: glyph, in: font)
    x += font.advancement(forCGGlyph: glyph).width + 4
  }
  return path
}

func draw(_ pixels: Int) -> Data {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let unit = Double(pixels) / 1024
  NSGraphicsContext.current!.cgContext.scaleBy(x: unit, y: unit)
  // Black plate with a soft light along the top edge, as T3 Code's icon has.
  let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 190, yRadius: 190)
  NSColor.black.setFill()
  plate.fill()
  NSGraphicsContext.saveGraphicsState()
  plate.addClip()
  plate.lineWidth = 6
  NSColor(white: 1, alpha: 0.13).setStroke()
  plate.stroke()
  NSGraphicsContext.restoreGraphicsState()

  // The letters fill the same box as "T3" does there, white at the top and grey at the bottom.
  let letters = outline("O2", font: NSFont(name: "AvenirNext-Bold", size: 500)!)
  let box = NSRect(x: 180, y: 312, width: 650, height: 392)
  let bounds = letters.bounds
  let scale = min(box.width / bounds.width, box.height / bounds.height)
  var fit = AffineTransform(translationByX: 512, byY: box.midY)
  fit.scale(scale)
  fit.translate(x: -bounds.midX, y: -bounds.midY)
  letters.transform(using: fit)
  NSGradient(colors: [.white, NSColor(white: 0.93, alpha: 1), NSColor(white: 0.55, alpha: 1)], atLocations: [0, 0.35, 1], colorSpace: .deviceRGB)!
    .draw(in: letters, angle: -90)
  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
  try draw(size).write(to: set.appending(path: "icon_\(size)x\(size).png"))
  try draw(size * 2).write(to: set.appending(path: "icon_\(size)x\(size)@2x.png"))
}
let tool = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", folder.appending(path: "AppIcon.icns").path])
tool.waitUntilExit()
try FileManager.default.removeItem(at: set)
