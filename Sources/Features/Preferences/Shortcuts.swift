import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The shortcut being changed or added.
@Observable final class KeyDraft: Identifiable {
  var row: KeyRow
  /// A further binding for a command chosen in the sheet, beside those it has.
  var isNew = false
  var chord: Chord?
  var when: String
  var problem: String?
  var isSaving = false

  init(_ row: KeyRow) {
    self.row = row
    chord = row.isUnassigned ? nil : row.chord
    when = row.isUnassigned && row.when == "false" ? (Keys.standard(for: row, among: [])?.when ?? "") : row.when
  }

  /// T3's "Add keybinding": any command, which can have several.
  static func adding(_ command: String) -> KeyDraft {
    let draft = KeyDraft(KeyRow(command: command, source: command.hasPrefix("script.") ? .project : .custom))
    draft.isNew = true
    return draft
  }

  /// Sends one of the calls below and keeps the shortcuts the server answers with. False when it refused.
  func send(_ call: (method: String, payload: JSON)?, to server: Server) async -> Bool {
    guard let call else { return false }
    isSaving = true
    problem = nil
    defer { isSaving = false }
    do {
      guard let connection = server.connection else { throw NotConnected(name: server.name) }
      let result = try await connection.call(call.method, call.payload, limit: .seconds(30))
      if let rules = result["keybindings"] { Store.shared.keep(keybindings: rules, of: server) }
      return true
    } catch {
      problem = Failures.describe(error)
      return false
    }
  }

  /// T3's call to add or change a binding.
  static func upsert(_ command: String, chord: Chord, when: String, replacing row: KeyRow) -> (String, JSON) {
    var rule = target(command, chord, When.tidy(when))
    if let old = row.chord { rule["replace"] = .object(target(command, old, row.when)) }
    return ("server.upsertKeybinding", .object(rule))
  }

  /// A default is kept from coming back with a condition that never holds. Others are removed.
  static func unassign(_ row: KeyRow) -> (String, JSON)? {
    guard let chord = row.chord else { return nil }
    if Keys.standard.contains(where: { $0.command == row.command }) {
      return upsert(row.command, chord: chord, when: "false", replacing: row)
    }
    return ("server.removeKeybinding", .object(target(row.command, chord, row.when)))
  }

  private static func target(_ command: String, _ chord: Chord, _ when: String) -> [String: JSON] {
    var target: [String: JSON] = ["command": .string(command), "key": .string(chord.value)]
    if !when.isEmpty { target["when"] = .string(when) }
    return target
  }
}

/// Every command with its keys, saved to the server as T3 does.
struct ShortcutsPane: View {
  var body: some View {
    Pane(reach: .one) { servers in
      if let server = servers.first { ShortcutList(server: server) }
    }
  }
}

private struct ShortcutList: View {
  @Environment(AppModel.self) private var model
  let server: Server

  private var query: String { Store.shared.keyQuery }
  private var store: Store { .shared }

  var body: some View {
    @Bindable var store = Store.shared
    let rules = store.configs[server.id]?["keybindings"]?.array
    let rows = Keys.rows(rules ?? [], extra: scripts)
    let shown = Keys.search(rows, query)
    let here = Set(Extensions.app.commands.map(\.id))
    // The keys the app obeys are those of this Mac's server, else of the first one.
    let used = model.localServer ?? model.servers.first
    Page {
      Section {
        SearchField("Command, Keys or Condition", text: $store.keyQuery)
          .id("keybindings")
        HStack {
          Button("Add Keybinding…", systemImage: "plus") { store.keyDraft = KeyDraft.adding(commands.first ?? "") }
            .disabled(server.status != .online || rules == nil)
          Spacer()
          Button("Open keybindings.json") { openFile() }
            .disabled(file == nil || server.editor == nil)
            .help(server.editor == nil ? "Opening files needs an editor on this Mac" : "Open the file in your editor")
        }
      } footer: {
        if let used, used.id != server.id { Text("This app uses the shortcuts of \(used.name).") }
      }
      if rules == nil {
        ProgressView("Loading shortcuts…").frame(maxWidth: .infinity)
      } else if shown.isEmpty {
        ContentUnavailableView.search(text: query).frame(maxWidth: .infinity)
      } else {
        ForEach(Keys.groups.map(\.title) + ["Other"], id: \.self) { group in
          let list = shown.filter { Keys.group($0.command) == group }
          if !list.isEmpty {
            Section(group) {
              ForEach(list) { row in line(row, among: rows, isHere: here.contains(row.command) || row.command.hasPrefix("script.")) }
            }
          }
        }
      }
    }
    .sheet(item: $store.keyDraft) { KeyEditor(draft: $0, server: server, rows: rows, commands: commands) }
  }

  private var commands: [String] { (Keys.commands + scripts).sorted { Keys.label($0) < Keys.label($1) } }

  /// Where the server keeps the shortcuts.
  private var file: String? { store.configs[server.id]?["keybindingsConfigPath"]?.string }

  private func openFile() {
    guard let file, let editor = server.editor, let connection = server.connection else { return }
    Task {
      do { try await connection.open(file, in: editor, line: nil) } catch { store.failure = "Unable to open keybindings file: \(Failures.describe(error))" }
    }
  }

  private var scripts: [String] {
    var lists = [server.settings["defaultProjectScripts"]]
    lists += (server.settings["projectSettingsOverrides"]?.object ?? [:]).values.map { $0["defaultProjectScripts"] }
    return lists.flatMap { $0?.array ?? [] }.compactMap { $0["id"]?.string.map { "script.\($0).run" } }.sorted()
  }

  private func line(_ row: KeyRow, among rows: [KeyRow], isHere: Bool) -> some View {
    let conflicts = row.chord.map { Keys.conflicts($0, when: row.when, with: rows, except: row.id) } ?? []
    let detail = [
      row.isUnassigned || row.when.isEmpty ? nil : row.when == "!terminalFocus" ? "Except in the terminal" : "When \(row.when)", row.source == .custom ? "Custom" : nil, isHere ? nil : "Not in this app",
    ].compactMap(\.self).joined(separator: " · ")
    return LabeledContent {
      Button(row.shortcutLabel) { store.keyDraft = KeyDraft(row) }
        .accessibilityLabel("Change shortcut for \(row.label): \(row.shortcutLabel)")
        .disabled(server.status != .online)
    } label: {
      Text(row.label)
      if !detail.isEmpty { Text(detail) }
      if !row.isUnassigned, !conflicts.isEmpty {
        Label("Also used by \(conflicts.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
      }
    }
  }
}

private struct KeyEditor: View {
  @Environment(\.dismiss) private var dismiss
  @Bindable var draft: KeyDraft
  let server: Server
  let rows: [KeyRow]
  var commands: [String] = []
  @State private var monitor: Any?

  private var row: KeyRow { draft.row }

  var body: some View {
    let conflicts = draft.chord.map { Keys.conflicts($0, when: draft.when, with: rows, except: row.id) } ?? []
    let isValid = draft.when.trimmingCharacters(in: .whitespaces).isEmpty || When(parsing: draft.when) != nil
    let standard = Keys.standard(for: row, among: rows)
    VStack(spacing: 0) {
      Form {
        Section(draft.isNew ? "Add Keybinding" : row.label) {
          if draft.isNew {
            Picker("Command", selection: Binding(get: { row.command }, set: { draft.row = KeyRow(command: $0, source: .custom) })) {
              ForEach(commands, id: \.self) { Text(Keys.label($0)).tag($0) }
            }
          }
          LabeledContent("Shortcut") {
            Text(monitor != nil ? "Press the keys… Esc cancels" : draft.chord?.label ?? "Unassigned")
              .foregroundStyle(monitor != nil || draft.chord == nil ? .secondary : .primary)
            Button(monitor == nil ? "Record" : "Cancel Recording") { monitor == nil ? record() : stop() }
          }
          TextField("When", text: $draft.when, prompt: Text("Always"))
          if !isValid { Label("Use names with !, &&, || and parentheses.", systemImage: "exclamationmark.triangle") }
          if !conflicts.isEmpty { Label("Also used by \(conflicts.joined(separator: ", "))", systemImage: "exclamationmark.triangle") }
          if let problem = draft.problem { Label(problem, systemImage: "exclamationmark.triangle") }
        }
      }
      .formStyle(.grouped)
      HStack {
        if !draft.isNew, !row.isUnassigned { Button("Remove Shortcut") { send(KeyDraft.unassign(row)) } }
        if !draft.isNew, let standard, standard.chord != row.chord || standard.when != row.when {
          Button("Reset to Default") { send(KeyDraft.upsert(row.command, chord: standard.chord!, when: standard.when, replacing: row)) }
        }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(draft.isNew ? "Add" : "Save") {
          if let chord = draft.chord { send(KeyDraft.upsert(row.command, chord: chord, when: draft.when, replacing: row)) }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(draft.chord == nil || !isValid || (!draft.isNew && draft.chord == row.chord && When.tidy(draft.when) == row.when))
      }
      .disabled(draft.isSaving)
      .padding([.horizontal, .bottom], 20)
    }
    .frame(width: 460)
    .onDisappear(perform: stop)
  }

  /// Takes the next press before the menu or a command can act on it.
  private func record() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      if event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
        stop()
      } else if let chord = Chord(event) {
        draft.chord = chord
        stop()
      }
      return nil
    }
  }

  private func stop() {
    monitor.map(NSEvent.removeMonitor)
    monitor = nil
  }

  private func send(_ call: (method: String, payload: JSON)?) {
    Task { if await draft.send(call, to: server) { dismiss() } }
  }
}

extension Chord {
  /// The press as T3 records it: the character of the key, or its name, after the modifiers held.
  init?(_ event: NSEvent) {
    let named = [
      36: "enter", 76: "enter", 48: "tab", 49: " ", 51: "backspace", 53: "escape", 117: "delete", 115: "home", 119: "end",
      116: "pageup", 121: "pagedown", 123: "arrowleft", 124: "arrowright", 125: "arrowdown", 126: "arrowup", 122: "f1", 120: "f2",
      99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12",
    ]
    // Where the American keyboard has these, for layouts that print something else there.
    let places = [
      0: "a", 11: "b", 8: "c", 2: "d", 14: "e", 3: "f", 5: "g", 4: "h", 34: "i", 38: "j", 40: "k", 37: "l", 46: "m", 45: "n", 31: "o",
      35: "p", 12: "q", 15: "r", 1: "s", 17: "t", 32: "u", 9: "v", 13: "w", 7: "x", 16: "y", 6: "z", 50: "`", 42: "\\", 33: "[",
      30: "]", 43: ",", 47: ".", 44: "/", 41: ";", 39: "'", 24: "=", 27: "-", 29: "0", 18: "1", 19: "2", 20: "3", 21: "4",
      23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
    ]
    let code = Int(event.keyCode)
    let printed = event.characters(byApplyingModifiers: [])?.lowercased()
    let character = printed.flatMap { $0.count == 1 && $0.unicodeScalars.allSatisfy { $0.value > 32 && $0.value < 127 } ? $0 : nil }
    guard let key = named[code] ?? character ?? places[code] else { return nil }
    let flags = event.modifierFlags
    self.init(
      key: key, mod: flags.contains(.command), ctrl: flags.contains(.control), alt: flags.contains(.option), shift: flags.contains(.shift))
  }
}
