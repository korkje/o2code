import Foundation
import T3Kit

/// T3's project scripts (projectScripts.ts, shared and web).

struct Script: Equatable, Identifiable {
  static let icons: [(id: String, label: String, symbol: String)] = [
    ("play", "Play", "play"), ("test", "Test", "flask"), ("lint", "Lint", "checklist"),
    ("configure", "Configure", "wrench.adjustable"), ("build", "Build", "hammer"), ("debug", "Debug", "ant"),
  ]
  /// T3 keys shortcuts by id, and its command names allow no longer ones.
  static let maxIdLength = 24

  var id: String
  var name: String
  var command: String
  var icon = "play"
  var runOnWorktreeCreate = false
  var waitsForSetup = false
  var runOnSettle = false
  var stopOnSettle = false
  var previewUrl: String?
  var opensPreview = false
  /// What a newer server keeps with a script, so saving doesn't drop it.
  private var extra: [String: JSON] = [:]

  init(id: String, name: String, command: String, icon: String = "play") {
    (self.id, self.name, self.command, self.icon) = (id, name, command, icon)
  }

  var symbol: String { Script.icons.first { $0.id == icon }?.symbol ?? "play" }

  private static let known: Set = [
    "id", "name", "command", "icon", "runOnWorktreeCreate", "async", "runOnSettle", "stopOnSettle", "previewUrl", "autoOpenPreview",
  ]

  init?(_ json: JSON) {
    guard let id = json["id"]?.string, let name = json["name"]?.string, let command = json["command"]?.string else { return nil }
    self.init(id: id, name: name, command: command, icon: json["icon"]?.string ?? "play")
    runOnWorktreeCreate = json["runOnWorktreeCreate"]?.bool ?? false
    waitsForSetup = runOnWorktreeCreate && json["async"]?.bool == false
    runOnSettle = json["runOnSettle"]?.bool ?? false
    stopOnSettle = json["stopOnSettle"]?.bool ?? false
    previewUrl = json["previewUrl"]?.string
    opensPreview = json["autoOpenPreview"]?.bool ?? false
    extra = (json.object ?? [:]).filter { !Script.known.contains($0.key) }
  }

  var json: JSON {
    var fields = extra
    fields["id"] = .string(id)
    fields["name"] = .string(name)
    fields["command"] = .string(command)
    fields["icon"] = .string(icon)
    fields["runOnWorktreeCreate"] = .bool(runOnWorktreeCreate)
    if runOnWorktreeCreate && waitsForSetup { fields["async"] = false }
    if runOnSettle { fields["runOnSettle"] = true }
    if stopOnSettle { fields["stopOnSettle"] = true }
    if let previewUrl {
      fields["previewUrl"] = .string(previewUrl)
      fields["autoOpenPreview"] = .bool(opensPreview)
    }
    return .object(fields)
  }

  // MARK: Lists

  static func list(_ json: JSON?) -> [Script]? { json?.array.map { $0.compactMap(Script.init) } }

  /// Which list a project uses. `projectScripts` is what the project itself still carries from older servers.
  static func resolve(settings: JSON, projectId: String, projectScripts: [Script]) -> [Script] {
    if let own = list(settings["projectSettingsOverrides"]?[projectId]?["defaultProjectScripts"]) { return own }
    let shared = list(settings["defaultProjectScripts"]) ?? []
    if settings["projectSettingsFolded"]?.bool == true { return shared }
    let legacy = settings["projectScriptOverrides"]?[projectId]
    if legacy?.isNull == true { return shared }
    return list(legacy) ?? (projectScripts.isEmpty ? shared : projectScripts)
  }

  /// The one the button runs: not a setup or settle script when there is another.
  static func primary(_ scripts: [Script]) -> Script? {
    scripts.first { !$0.runOnWorktreeCreate && !$0.runOnSettle } ?? scripts.first { !$0.runOnSettle }
  }

  var menuName: String {
    switch (runOnWorktreeCreate, runOnSettle) {
    case (true, true): "\(name) (setup, on settle)"
    case (true, false): "\(name) (setup)"
    case (false, true): "\(name) (on settle)"
    case (false, false): name
    }
  }

  /// Only one script sets a worktree up and only one runs on settle; the one saved takes the role.
  func releasing(for saved: Script) -> Script {
    var next = self
    if saved.runOnWorktreeCreate && runOnWorktreeCreate { (next.runOnWorktreeCreate, next.waitsForSetup) = (false, false) }
    if saved.runOnSettle && runOnSettle { next.runOnSettle = false }
    return next
  }

  /// The list with this one added or replaced.
  static func saving(_ script: Script, into scripts: [Script]) -> [Script] {
    var next = scripts.map { $0.id == script.id ? script : $0.releasing(for: script) }
    if !next.contains(where: { $0.id == script.id }) { next.append(script) }
    return next
  }

  // MARK: Ids and shortcuts

  /// T3's command name for a script, when the id can carry a shortcut.
  static func command(for id: String) -> String? {
    id.count <= maxIdLength && id.wholeMatch(of: /[a-z0-9][a-z0-9-]*/) != nil ? "script.\(id).run" : nil
  }

  static func nextId(_ name: String, taken: some Sequence<String>) -> String {
    let taken = Set(taken)
    var base = name.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-")
    if base.count > maxIdLength { base = String(base.prefix(maxIdLength)).trimmingCharacters(in: ["-"]) }
    if base.isEmpty { base = "script" }
    if !taken.contains(base) { return base }
    for suffix in 2..<10_000 {
      var candidate = "\(base)-\(suffix)"
      if candidate.count > maxIdLength { candidate = "\(base.prefix(max(1, maxIdLength - String(suffix).count - 1)))-\(suffix)" }
      if !taken.contains(candidate) { return candidate }
    }
    return String("\(base)-\(UUID().uuidString.lowercased())".prefix(maxIdLength))
  }

  // MARK: Running

  static func environment(project: String, worktree: String?) -> JSON {
    var env: [String: JSON] = ["T3CODE_PROJECT_ROOT": .string(project)]
    if let worktree { env["T3CODE_WORKTREE_PATH"] = .string(worktree) }
    return .object(env)
  }

  /// The leading space keeps it out of shell history; CR is what Enter sends.
  static func terminalInput(_ command: String) -> String {
    " " + command.replacing("\r\n", with: "\r").replacing("\n", with: "\r") + "\r"
  }
}

/// A script offered by the project's checked-in t3.json.
enum ProjectFile {
  static func scripts(_ contents: String) -> [Script] {
    guard let file = try? JSON.parse(strict(contents)), let entries = file["scripts"]?.array, entries.count <= 50 else { return [] }
    var scripts: [Script] = []
    for entry in entries {
      // One broken entry makes the whole file invalid, as in T3.
      guard let name = entry["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
        let command = entry["command"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty,
        command.count <= 4096
      else { return [] }
      var script = Script(id: name, name: name, command: command, icon: entry["icon"]?.string ?? "play")
      script.runOnWorktreeCreate = entry["runOnWorktreeCreate"]?.bool ?? false
      script.waitsForSetup = script.runOnWorktreeCreate && entry["async"]?.bool == false
      script.runOnSettle = entry["runOnSettle"]?.bool ?? false
      script.stopOnSettle = entry["stopOnSettle"]?.bool ?? false
      script.previewUrl = entry["previewUrl"]?.string
      script.opensPreview = script.previewUrl != nil && entry["autoOpenPreview"]?.bool == true
      scripts.append(script)
    }
    return scripts
  }

  /// The ones not already there under the same command or name.
  static func importable(_ file: [Script], into scripts: [Script]) -> [Script] {
    file.filter { offered in
      !scripts.contains { $0.command == offered.command || $0.name.lowercased() == offered.name.lowercased() }
    }
  }

  /// Plain JSON from JSON with comments and trailing commas.
  static func strict(_ text: String) -> String {
    var out = String.UnicodeScalarView()
    var input = text.unicodeScalars[...]
    var inString = false
    while let next = input.popFirst() {
      if inString {
        out.append(next)
        if next == "\\", let escaped = input.popFirst() { out.append(escaped) } else if next == "\"" { inString = false }
      } else if next == "/", input.first == "/" {
        input = input.drop { $0 != "\n" }
      } else if next == "/", input.first == "*" {
        input = input.dropFirst()
        while let inner = input.popFirst(), !(inner == "*" && input.first == "/") {}
        input = input.dropFirst()
        out.append(" ")
      } else {
        if next == "}" || next == "]" {
          // A comma with nothing after it goes.
          if let last = out.lastIndex(where: { !$0.properties.isWhitespace }), out[last] == "," { out.remove(at: last) }
        }
        inString = next == "\""
        out.append(next)
      }
    }
    return String(out)
  }
}
