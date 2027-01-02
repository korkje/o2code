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
    (plainview, "Plainview", "dev.ola.plainview"),
  ]
  private static let plainview = "plainview"
  private static var icons: [String: NSImage?] = [:]

  package static func name(_ id: String) -> String { known.first { $0.id == id }?.name ?? id.capitalized }

  /// The app's own icon, when it is on this Mac.
  package static func icon(_ id: String) -> NSImage? {
    if let found = icons[id] { return found }
    let icon = app(id).map { NSWorkspace.shared.icon(forFile: $0.path) }
    icon?.size = NSSize(width: 16, height: 16)
    icons[id] = .some(icon)
    return icon
  }

  /// Those on this Mac that T3 does not know, and that are opened from here.
  package static var own: [String] { app(plainview) == nil ? [] : [plainview] }

  private static func app(_ id: String) -> URL? {
    known.first { $0.id == id }?.app.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
  }

  /// What tells Plainview to open a file or folder. The line follows the path.
  package static func argument(_ path: String, line: Int?) -> String { line.map { "\(path):\($0)" } ?? path }

  /// Opens with the app's own command, or says no when T3 is the one to do it.
  package static func open(_ path: String, in editor: String, line: Int?) async throws -> Bool {
    guard editor == plainview else { return false }
    guard let app = app(editor) else { throw Failure("Plainview is no longer on this Mac.") }
    let argument = argument(path, line: line)
    // Another app in front of the person would be in their way during a test run.
    if AppModel.isStudio { print("plainview*:", argument); return true }
    NSApp.yieldActivation(toApplicationWithBundleIdentifier: "dev.ola.plainview")
    try await run(app.appending(path: "Contents/MacOS/plainview"), argument)
    return true
  }

  @concurrent private static func run(_ command: URL, _ argument: String) async throws {
    let process = Process()
    process.executableURL = command
    process.arguments = ["--", argument]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
      process.terminationHandler = { $0.terminationStatus == 0 ? done.resume() : done.resume(throwing: Failure("Plainview could not open \(argument).")) }
      do { try process.run() } catch {
        process.terminationHandler = nil
        done.resume(throwing: error)
      }
    }
  }

  private nonisolated struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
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
  package func open(_ path: String, in editor: String, line: Int? = nil) async throws {
    if try await Editors.open(path, in: editor, line: line) { return }
    try await connection?.open(path, in: editor, line: line)
  }

  /// Where files and folders open. Only an editor on this Mac can be opened from here.
  package var editor: String? { isThisMac ? Editors.preferred(among: editors, last: Choices.shared.lastEditor) : nil }
}
