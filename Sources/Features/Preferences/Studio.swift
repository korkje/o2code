import AppKit
import O2Core
import T3Kit

extension PreferencesFeature {
  /// Steps for dev/studio.sh. They go the same way as the controls do.
  static func addStudioSteps(to app: inout Extensions) {
    app.studioSteps["settings-search"] = { value, _, model in model.settingsQuery = value }
    app.studioSteps["settings-find"] = { value, _, model in model.foundSetting = value }
    app.studioSteps["settings-scope"] = { value, _, model in Store.shared.scope = model.servers.first { $0.name == value }?.id }
    app.studioSteps["settings-project"] = { value, _, model in
      Store.shared.project = model.servers.flatMap(\.shell.projects).first { $0.title == value }?.id
    }
    app.studioSteps["settings-keys"] = { value, _, _ in Store.shared.keyQuery = value }
    // `settings-set:path={json}`, on the machine in view, for the project in view after a `#`.
    app.studioSteps["settings-set"] = { value, _, model in
      let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
      guard parts.count == 2, let new = try? JSON.parse(parts[1]) else { return print("settings-set wants path=json") }
      let project = parts[0].hasPrefix("#") ? Store.shared.project : nil
      let path = String(parts[0].drop { $0 == "#" })
      let servers = model.server(Store.shared.scope).map { [$0] } ?? model.servers
      await Store.shared.save(to: servers) { _, settings in Rules.patch(path, to: new, in: settings, project: project) }.value
    }
    app.studioSteps["settings-print"] = { value, _, model in
      for server in model.servers {
        let project = value.hasPrefix("#") ? Store.shared.project : nil
        let path = String(value.drop { $0 == "#" })
        print("\(path) on \(server.name):", Rules.value(path, in: Store.shared.settings(of: server), project: project).serialized())
      }
      print("failure:", Store.shared.failure ?? "none")
    }
    // `settings-record:command keys` opens a shortcut's sheet with the keys recorded.
    app.studioSteps["settings-record"] = { value, _, model in
      let parts = value.split(separator: " ").map(String.init)
      guard let server = model.server(Store.shared.scope) ?? model.localServer ?? model.servers.first else { return }
      let rows = Keys.rows(Store.shared.configs[server.id]?["keybindings"]?.array ?? [])
      guard let row = rows.first(where: { $0.command == parts.first }) else { return print("no such command") }
      let draft = KeyDraft(row)
      if parts.count > 1 { draft.chord = Chord(parsing: parts[1]) }
      Store.shared.keyDraft = draft
    }
    // `settings-device:name=json` changes a setting of this Mac, and `settings-restore:` puts all back.
    app.studioSteps["settings-device"] = { value, _, _ in
      let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
      guard parts.count == 2, let setting = DeviceSetting.named(parts[0]), let new = try? JSON.parse(parts[1]) else { return print("settings-device wants name=json") }
      if setting.isDevice { Device.shared[setting.name] = new } else { Choices.shared[setting.name] = new }
    }
    app.studioSteps["settings-restore"] = { _, _, _ in
      print("changed:", DeviceSetting.changedNow.map(\.name))
      DeviceSetting.changedNow.forEach { $0.reset() }
      print("after:", DeviceSetting.changedNow.map(\.name))
    }
    // `settings-add:command keys` opens the sheet for a new shortcut.
    app.studioSteps["settings-add"] = { value, _, _ in
      let parts = value.split(separator: " ").map(String.init)
      let draft = KeyDraft.adding(parts.first ?? "sidebar.toggle")
      if parts.count > 1 { draft.chord = Chord(parsing: parts[1]) }
      Store.shared.keyDraft = draft
    }
    // `settings-save:save`, `reset` or `remove` does what the sheet's button does; the sheet itself can't be clicked.
    app.studioSteps["settings-save"] = { value, _, model in
      guard let draft = Store.shared.keyDraft else { return print("no sheet") }
      guard let server = model.server(Store.shared.scope) ?? model.localServer ?? model.servers.first else { return }
      let row = draft.row
      let rows = Keys.rows(Store.shared.configs[server.id]?["keybindings"]?.array ?? [])
      let call: (method: String, payload: JSON)? = switch value {
      case "remove": KeyDraft.unassign(row)
      case "reset": Keys.standard(for: row, among: rows).map { KeyDraft.upsert(row.command, chord: $0.chord!, when: $0.when, replacing: row) }
      default: draft.chord.map { KeyDraft.upsert(row.command, chord: $0, when: draft.when, replacing: row) }
      }
      if await draft.send(call, to: server) { Store.shared.keyDraft = nil }
      print(value, row.command, "now:", Keys.rows(Store.shared.configs[server.id]?["keybindings"]?.array ?? []).filter { $0.command == row.command }.map { "\($0.shortcutLabel) \($0.when)" }, "| problem", draft.problem ?? "none")
    }
    // `settings-press:title` answers a dialog with that button. A test never opens one, so it can't be clicked.
    app.studioSteps["settings-press"] = { value, window, _ in
      func buttons(_ view: NSView) -> [NSButton] { (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons) }
      let dialogs = NSApp.windows.filter { $0 !== window }.compactMap(\.contentView)
      guard let button = dialogs.flatMap(buttons).first(where: { $0.title == value }) else { return print("no button \(value)") }
      // The button would close its dialog through a parent that one never opened doesn't have.
      if let dialog = button.window { window.endSheet(dialog, returnCode: NSApplication.ModalResponse(rawValue: button.tag)) }
    }
    app.studioSteps["settings-commands"] = { _, _, model in
      let here = Set(Extensions.app.commands.map(\.id))
      print("in this app:", Keys.commands.filter(here.contains).count, "| not:", Keys.commands.filter { !here.contains($0) }.joined(separator: " "))
      print("only here:", here.subtracting(Keys.commands).sorted().joined(separator: " "))
    }
  }
}
