import AppKit

/// The editors T3 can open a folder in, by its names for them.
package enum Editors {
  /// In the order T3 picks the first one from.
  private static let known: [(id: String, name: String, app: String?)] = [
    ("cursor", "Cursor", "com.todesktop.230313mzl4w4u92"), ("trae", "Trae", "com.trae.app"), ("kiro", "Kiro", "dev.kiro.desktop"),
    ("vscode", "VS Code", "com.microsoft.VSCode"), ("vscode-insiders", "VS Code Insiders", "com.microsoft.VSCodeInsiders"),
    ("vscodium", "VSCodium", "com.vscodium"), ("zed", "Zed", "dev.zed.Zed"), ("antigravity", "Antigravity", "com.google.antigravity"),
    ("idea", "IntelliJ IDEA", "com.jetbrains.intellij"), ("aqua", "Aqua", "com.jetbrains.aqua"), ("clion", "CLion", "com.jetbrains.CLion"),
    ("datagrip", "DataGrip", "com.jetbrains.datagrip"), ("dataspell", "DataSpell", "com.jetbrains.dataspell"),
    ("goland", "GoLand", "com.jetbrains.goland"), ("phpstorm", "PhpStorm", "com.jetbrains.PhpStorm"),
    ("pycharm", "PyCharm", "com.jetbrains.pycharm"), ("rider", "Rider", "com.jetbrains.rider"), ("rubymine", "RubyMine", "com.jetbrains.rubymine"),
    ("rustrover", "RustRover", "com.jetbrains.rustrover"), ("webstorm", "WebStorm", "com.jetbrains.WebStorm"),
    ("file-manager", "Finder", "com.apple.finder"), ("devin", "Devin", nil),
  ]
  private static var icons: [String: NSImage?] = [:]

  package static func name(_ id: String) -> String { known.first { $0.id == id }?.name ?? id.capitalized }

  /// The app's own icon, when it is on this Mac.
  package static func icon(_ id: String) -> NSImage? {
    if let found = icons[id] { return found }
    let app = known.first { $0.id == id }?.app.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    let icon = app.map { NSWorkspace.shared.icon(forFile: $0.path) }
    icon?.size = NSSize(width: 16, height: 16)
    icons[id] = .some(icon)
    return icon
  }

  /// The one used last, or else the first T3 knows.
  package static func preferred(among available: [String], last: String?) -> String? {
    if let last, available.contains(last) { return last }
    return known.first { available.contains($0.id) }?.id ?? available.first
  }
}

extension Choices {
  package var lastEditor: String? {
    get { self["lastEditor"]?.string }
    set { self["lastEditor"] = newValue.map { .string($0) } }
  }
}

extension Server {
  /// Where files and folders open. Only an editor on this Mac can be opened from here.
  package var editor: String? { isThisMac ? Editors.preferred(among: editors, last: Choices.shared.lastEditor) : nil }
}
