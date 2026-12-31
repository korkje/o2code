import AppKit
import O2Core
import Observation
import SwiftUI
import T3Kit

/// A shortcut as the server's key settings hold it.
struct Keys: Equatable {
  var key: String
  var command = false
  var control = false
  var option = false
  var shift = false

  init(key: String, command: Bool = false, control: Bool = false, option: Bool = false, shift: Bool = false) {
    (self.key, self.command, self.control, self.option, self.shift) = (key, command, control, option, shift)
  }

  /// One resolved rule of the server. `mod` is Command on a Mac.
  init?(_ shortcut: JSON?) {
    guard let shortcut, let key = shortcut["key"]?.string else { return nil }
    self.init(
      key: key, command: shortcut["modKey"]?.bool == true || shortcut["metaKey"]?.bool == true,
      control: shortcut["ctrlKey"]?.bool == true, option: shortcut["altKey"]?.bool == true, shift: shortcut["shiftKey"]?.bool == true)
  }

  private static let named: [String: (label: String, equivalent: KeyEquivalent, code: UInt16)] = [
    "space": ("Space", .space, 49), "enter": ("↩", .return, 36), "tab": ("⇥", .tab, 48), "esc": ("⎋", .escape, 53),
    "backspace": ("⌫", .delete, 51), "arrowup": ("↑", .upArrow, 126), "arrowdown": ("↓", .downArrow, 125),
    "arrowleft": ("←", .leftArrow, 123), "arrowright": ("→", .rightArrow, 124), "home": ("↖", .home, 115), "end": ("↘", .end, 119),
    "pageup": ("⇞", .pageUp, 116), "pagedown": ("⇟", .pageDown, 121),
  ]

  /// T3's spelling, such as `mod+shift+k`.
  var value: String {
    ((command ? ["mod"] : []) + (control ? ["ctrl"] : []) + (option ? ["alt"] : []) + (shift ? ["shift"] : []) + [key]).joined(separator: "+")
  }

  var label: String {
    (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + (Keys.named[key]?.label ?? key.uppercased())
  }

  var shortcut: KeyboardShortcut? {
    guard let equivalent = Keys.named[key]?.equivalent ?? (key.count == 1 ? KeyEquivalent(key.first!) : nil) else { return nil }
    var modifiers: EventModifiers = []
    if command { modifiers.insert(.command) }
    if control { modifiers.insert(.control) }
    if option { modifiers.insert(.option) }
    if shift { modifiers.insert(.shift) }
    return KeyboardShortcut(equivalent, modifiers: modifiers)
  }

  /// A key press, when it can be a shortcut: one with Command, Control or Option.
  init?(_ event: NSEvent) {
    let flags = event.modifierFlags
    guard flags.contains(.command) || flags.contains(.control) || flags.contains(.option) else { return nil }
    let named = Keys.named.first { $0.value.code == event.keyCode }?.key
    guard let key = named ?? event.characters(byApplyingModifiers: [])?.lowercased(), !key.isEmpty, named != nil || key.count == 1 else { return nil }
    self.init(
      key: key, command: flags.contains(.command), control: flags.contains(.control), option: flags.contains(.option),
      shift: flags.contains(.shift))
  }
}

/// What the script row and editor work on.
struct ScriptContext {
  var server: Server
  var thread: ThreadSummary
  var project: Project
}

/// The editor's starting point. `scriptId` is nil for a new script.
struct ScriptDraft {
  var server: Server.ID
  var projectId: String
  var scriptId: String?
  var script: Script
  var keys: Keys?
}

/// Project scripts, what t3.json offers and the shortcuts for them.
@Observable final class Scripts {
  static let shared = Scripts()

  /// Scripts older servers keep on the project itself.
  private(set) var projectScripts: [Ref: [Script]] = [:]
  private(set) var file: [Ref: [Script]] = [:]
  /// Shortcuts by server, then by T3's command name.
  private(set) var shortcuts: [Server.ID: [String: Keys]] = [:]
  private var lastRun: [Ref: String] = [:]

  func context(_ model: AppModel) -> ScriptContext? {
    guard let thread = model.selectedThread, let server = model.server(thread.serverId), let project = model.project(thread.projectRef) else {
      return nil
    }
    return ScriptContext(server: server, thread: thread, project: project)
  }

  func scripts(_ context: ScriptContext) -> [Script] {
    Script.resolve(
      settings: context.server.settings, projectId: context.project.id, projectScripts: projectScripts[context.project.ref] ?? [])
  }

  /// The last one run here, else the first that isn't for setup or settling.
  func primary(_ context: ScriptContext) -> Script? {
    let scripts = scripts(context)
    let last = lastRun[context.project.ref] ?? (AppModel.isStudio ? nil : UserDefaults.standard.string(forKey: key(context.project.ref)))
    return scripts.first { $0.id == last } ?? Script.primary(scripts)
  }

  func keys(_ scriptId: String, on server: Server.ID) -> Keys? { Script.command(for: scriptId).flatMap { shortcuts[server]?[$0] } }

  private func key(_ project: Ref) -> String { "git.lastScript.\(project.server) \(project.id)" }

  // MARK: Reading

  func loadFile(_ context: ScriptContext) async {
    guard let connection = context.server.connection else { return }
    let payload: JSON = ["cwd": .string(context.project.path), "relativePath": "t3.json", "allowMissing": true]
    guard let result = try? await connection.call("projects.readFile", payload) else { return }
    file[context.project.ref] = ProjectFile.scripts(result["contents"]?.string ?? "")
  }

  /// The app's project list leaves scripts out, so one snapshot of the server's is read for them.
  func loadProjectScripts(_ connection: Connection, server: Server.ID) async {
    struct Done: Error {}
    do {
      try await connection.stream("orchestration.subscribeShell", [:]) { items in
        for item in items {
          guard let projects = item["snapshot"]?["projects"]?.array else { continue }
          for project in projects {
            guard let id = project["id"]?.string else { continue }
            projectScripts[Ref(server: server, id: id)] = Script.list(project["scripts"]) ?? []
          }
          throw Done()
        }
      }
    } catch {}
  }

  /// Later rules win, as when T3 matches a key.
  func followShortcuts(_ connection: Connection, server: Server.ID) async {
    try? await connection.stream("subscribeServerConfig", ["omitKeybindings": false]) { events in
      for event in events {
        if let rules = (event["config"]?["keybindings"] ?? event["payload"]?["keybindings"])?.array { take(rules, server: server) }
      }
    }
  }

  private func take(_ rules: [JSON], server: Server.ID) {
    var found: [String: Keys] = [:]
    for rule in rules {
      if let command = rule["command"]?.string, command.hasPrefix("script.") { found[command] = Keys(rule["shortcut"]) }
    }
    shortcuts[server] = found
  }

  // MARK: Running

  func run(_ script: Script, _ context: ScriptContext, model: AppModel) async {
    lastRun[context.project.ref] = script.id
    if !AppModel.isStudio { UserDefaults.standard.set(script.id, forKey: key(context.project.ref)) }
    do {
      guard let connection = context.server.connection else { throw ConnectionError.closed("not connected") }
      let terminals = try await Self.terminals(connection, thread: context.thread.id)
      // An idle terminal is used again; a script to stop on settle gets one of its own.
      let idle = script.stopOnSettle ? nil : Terminal.idle(terminals)
      let id = idle ?? Terminal.nextId(terminals.compactMap { $0["terminalId"]?.string })
      let worktree = context.thread.worktree
      var open: [String: JSON] = [
        "threadId": .string(context.thread.id), "terminalId": .string(id), "cwd": .string(worktree ?? context.project.path),
        "env": Script.environment(project: context.project.path, worktree: worktree), "stopOnSettle": .bool(script.stopOnSettle),
      ]
      if let worktree { open["worktreePath"] = .string(worktree) }
      if idle == nil { (open["cols"], open["rows"]) = (120, 30) }
      _ = try await connection.call("terminal.open", .object(open))
      _ = try await connection.call(
        "terminal.write",
        ["threadId": .string(context.thread.id), "terminalId": .string(id), "data": .string(Script.terminalInput(script.command))])
      model.requestedTerminal = id
      model.showsTerminal = true
    } catch {
      model.problem = "Failed to run script “\(script.name)”. \(Failures.describe(error))"
    }
  }

  private static func terminals(_ connection: Connection, thread: String) async throws -> [JSON] {
    struct Done: Error { var terminals: [JSON] }
    do {
      try await connection.stream("subscribeTerminalMetadata", [:]) { events in
        for event in events where event["type"]?.string == "snapshot" { throw Done(terminals: event["terminals"]?.array ?? []) }
      }
    } catch let done as Done {
      return done.terminals.filter { $0["threadId"]?.string == thread }
    }
    return []
  }

  // MARK: Changing

  func save(_ draft: ScriptDraft, model: AppModel) async throws {
    guard let server = model.server(draft.server), let connection = server.connection,
      let project = model.project(Ref(server: draft.server, id: draft.projectId))
    else { throw ConnectionError.closed("not connected") }
    let current = Script.resolve(
      settings: server.settings, projectId: project.id, projectScripts: projectScripts[project.ref] ?? [])
    var script = draft.script
    if draft.scriptId == nil { script.id = Script.nextId(script.name, taken: allIds(server)) }
    try await write(Script.saving(script, into: current), project: project.id, connection: connection)
    try await setKeys(draft.keys, for: script.id, server: server, connection: connection)
  }

  func delete(_ scriptId: String, project: String, server: Server, model: AppModel) async throws {
    guard let connection = server.connection else { throw ConnectionError.closed("not connected") }
    let current = Script.resolve(
      settings: server.settings, projectId: project, projectScripts: projectScripts[Ref(server: server.id, id: project)] ?? [])
    // A shortcut belongs to the id, which other projects may share.
    let elsewhere = (Script.list(server.settings["defaultProjectScripts"]) ?? []).contains { $0.id == scriptId }
      || (server.settings["projectSettingsOverrides"]?.object ?? [:]).contains { other, entry in
        other != project && (Script.list(entry["defaultProjectScripts"]) ?? []).contains { $0.id == scriptId }
      }
    try await write(current.filter { $0.id != scriptId }, project: project, connection: connection)
    if !elsewhere { try await setKeys(nil, for: scriptId, server: server, connection: connection) }
  }

  private func allIds(_ server: Server) -> [String] {
    var scripts = Script.list(server.settings["defaultProjectScripts"]) ?? []
    for entry in (server.settings["projectSettingsOverrides"]?.object ?? [:]).values {
      scripts += Script.list(entry["defaultProjectScripts"]) ?? []
    }
    for project in server.shell.projects {
      scripts += Script.resolve(settings: server.settings, projectId: project.id, projectScripts: projectScripts[project.ref] ?? [])
    }
    return scripts.map(\.id)
  }

  /// A project's entry is replaced whole, so its other settings are sent along.
  private func write(_ scripts: [Script], project: String, connection: Connection) async throws {
    let settings = try await connection.call("server.getSettings")
    var entry = settings["projectSettingsOverrides"]?[project]?.object ?? [:]
    entry["defaultProjectScripts"] = .array(scripts.map(\.json))
    _ = try await connection.call("server.updateSettings", ["patch": ["projectSettingsOverrides": .object([project: .object(entry)])]])
  }

  private func setKeys(_ keys: Keys?, for scriptId: String, server: Server, connection: Connection) async throws {
    guard let command = Script.command(for: scriptId) else {
      if keys != nil { throw ShortcutNotAllowed() }
      return
    }
    let previous = shortcuts[server.id]?[command]
    guard previous != keys else { return }
    let result: JSON
    if let keys {
      var rule: [String: JSON] = ["key": .string(keys.value), "command": .string(command)]
      if let previous { rule["replace"] = ["key": .string(previous.value), "command": .string(command)] }
      result = try await connection.call("server.upsertKeybinding", .object(rule))
    } else if let previous {
      result = try await connection.call("server.removeKeybinding", ["key": .string(previous.value), "command": .string(command)])
    } else {
      return
    }
    if let rules = result["keybindings"]?.array { take(rules, server: server.id) }
  }

  private struct ShortcutNotAllowed: LocalizedError {
    var errorDescription: String? { "This script can’t have a shortcut: its name is too long." }
  }
}

/// Terminal ids as T3 numbers them.
enum Terminal {
  static func number(_ id: String) -> Int? {
    id.lowercased().wholeMatch(of: /term(?:inal)?-([0-9]+)(?:-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})?/).flatMap { Int($0.1) }
  }

  static func nextId(_ ids: [String]) -> String {
    let used = Set(ids.compactMap(number))
    var next = 1
    while used.contains(next) { next += 1 }
    return "term-\(next)"
  }

  /// The lowest numbered shell with nothing running in it.
  static func idle(_ terminals: [JSON]) -> String? {
    terminals.filter { $0["hasRunningSubprocess"]?.bool != true }
      .compactMap { $0["terminalId"]?.string }
      .filter { number($0) != nil }
      .min { number($0)! < number($1)! }
  }
}
