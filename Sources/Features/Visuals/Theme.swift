import AppKit
import T3Kit

/// The variables T3 gives a page to draw with, filled with the Mac's own colours.
struct Theme: Equatable {
  var isDark: Bool
  var variables: [String: String]

  var appearance: String { isDark ? "dark" : "light" }

  /// What the thread's background and text are called in T3's pages.
  static func current(dark: Bool) -> Theme {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    var variables: [String: String] = [:]
    appearance.performAsCurrentDrawingAppearance {
      let background = rgb(.windowBackgroundColor)
      func solid(_ color: NSColor) -> String { hex(mix(color, over: background)) }
      func tint(_ color: NSColor) -> String { hex(mix(color.withAlphaComponent(0.14), over: background)) }
      let accent = readable(mix(.controlAccentColor, over: background), on: background)
      variables = [
        "--background": hex(background), "--foreground": solid(.labelColor), "--muted": solid(.quaternarySystemFill),
        "--muted-foreground": solid(.secondaryLabelColor), "--card": solid(.quaternarySystemFill), "--card-foreground": solid(.labelColor),
        "--popover": solid(.controlBackgroundColor), "--popover-foreground": solid(.labelColor), "--secondary": solid(.tertiarySystemFill),
        "--secondary-foreground": solid(.labelColor), "--border": solid(.separatorColor), "--input": solid(.separatorColor),
        "--ring": solid(.keyboardFocusIndicatorColor), "--primary": solid(.controlAccentColor), "--primary-foreground": "#ffffff",
        "--accent": hex(accent), "--accent-foreground": "#ffffff", "--accent-surface": tint(.controlAccentColor),
        "--accent-surface-foreground": solid(.linkColor), "--destructive": solid(.systemRed), "--destructive-foreground": solid(.systemRed),
        "--destructive-surface": tint(.systemRed), "--warning": solid(.systemOrange), "--warning-foreground": solid(.systemOrange),
        "--warning-surface": tint(.systemOrange), "--success": solid(.systemGreen), "--success-foreground": solid(.systemGreen),
        "--info": solid(.systemBlue), "--info-foreground": solid(.linkColor), "--code-background": solid(.quaternarySystemFill),
        "--code-foreground": solid(.labelColor), "--chart-1": hex(accent), "--chart-2": solid(.systemTeal), "--chart-3": solid(.systemOrange),
        "--chart-4": solid(.systemPurple), "--chart-5": solid(.systemPink), "--chart-6": solid(.systemGreen), "--radius": "0.625rem",
        "--font-sans": #"-apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif"#,
        "--font-mono": #""SF Mono", "SFMono-Regular", Menlo, Consolas, "Liberation Mono", monospace"#,
      ]
    }
    return Theme(isDark: dark, variables: variables)
  }

  // MARK: Colours

  nonisolated struct RGB: Equatable { var r, g, b: Double }

  nonisolated private static func rgb(_ color: NSColor) -> RGB {
    let color = color.usingColorSpace(.sRGB) ?? .gray
    return RGB(r: color.redComponent, g: color.greenComponent, b: color.blueComponent)
  }

  /// The colour as it looks over the background, since a page gets no see-through ones.
  nonisolated private static func mix(_ color: NSColor, over background: RGB) -> RGB {
    let top = rgb(color)
    let alpha = color.usingColorSpace(.sRGB)?.alphaComponent ?? 1
    func part(_ a: Double, _ b: Double) -> Double { a * alpha + b * (1 - alpha) }
    return RGB(r: part(top.r, background.r), g: part(top.g, background.g), b: part(top.b, background.b))
  }

  nonisolated static func hex(_ color: RGB) -> String {
    String(format: "#%02x%02x%02x", Int((color.r * 255).rounded()), Int((color.g * 255).rounded()), Int((color.b * 255).rounded()))
  }

  nonisolated static func contrast(_ a: RGB, _ b: RGB) -> Double {
    func luminance(_ c: RGB) -> Double {
      func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
      return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }
    let (first, second) = (luminance(a), luminance(b))
    return (max(first, second) + 0.05) / (min(first, second) + 0.05)
  }

  /// Moves a colour toward white or black until lines in it reach 3:1 on the background.
  nonisolated static func readable(_ ink: RGB, on paper: RGB) -> RGB {
    if contrast(ink, paper) >= 3 { return ink }
    let white = RGB(r: 1, g: 1, b: 1), black = RGB(r: 0, g: 0, b: 0)
    let target = contrast(white, paper) >= contrast(black, paper) ? 1.0 : 0
    var mixed = ink
    var step = 1.0
    while step <= 20, contrast(mixed, paper) < 3 {
      mixed = RGB(r: ink.r + (target - ink.r) * step / 20, g: ink.g + (target - ink.g) * step / 20, b: ink.b + (target - ink.b) * step / 20)
      step += 1
    }
    return mixed
  }

  // MARK: For a page

  private var json: JSON { .object(variables.mapValues(JSON.string)) }

  /// The part of a page's address it reads its first theme from.
  var fragment: String {
    let value: JSON = ["appearance": .string(appearance), "variables": json]
    var allowed = CharacterSet(charactersIn: "-_.!~*'()")
    allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    return "#t3-theme=" + (value.serialized().addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
  }

  /// What tells a page that is loaded already.
  var message: JSON {
    ["jsonrpc": "2.0", "method": "ui/notifications/host-context-changed", "params": ["theme": .string(appearance), "styles": ["variables": json]]]
  }
}
