import O2Core

/// The command palette, search across threads, and quick open.
package enum PaletteFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.overlay { PaletteOverlay() }
    app.commands += [
      AppCommand("commandPalette.toggle", "Search Everything…", symbol: "magnifyingglass", menu: .go, group: 3, shortcut: .init("k")) { _ in Palette.shared.toggle(.everything) },
      AppCommand("filePicker.toggle", "Open File…", symbol: "doc.text.magnifyingglass", menu: .go, group: 3, shortcut: .init("p"), isAvailable: { $0.folder != nil }) { _ in Palette.shared.toggle(.files) },
    ]
    // The palette's steps take the place of the plain folder picker.
    if let index = app.commands.firstIndex(where: { $0.id == "project.add" }) {
      app.commands[index] = AppCommand(
        "project.add", "Add Project…", symbol: "folder.badge.plus", menu: .file, isAvailable: { $0.servers.contains { $0.status == .online } }
      ) { model in
        Palette.shared.close()
        Palette.shared.addProject(model)
      }
    }
    app.studioSteps["palette-run"] = { value, _, model in
      let choices = Palette.shared.groups(model).flatMap(\.choices)
      guard let choice = value.isEmpty ? choices.first : choices.first(where: { $0.title.hasPrefix(value) }) else { return print("palette: no line", value) }
      if !choice.keepsOpen { Palette.shared.close() }
      choice.run(model)
      try? await Task.sleep(for: .seconds(1.5))
    }
    app.studioSteps["palette-back"] = { _, _, _ in Palette.shared.back() }
    app.studioSteps["palette"] = { value, _, model in
      if value != "?" { Palette.shared.query = value }
      try? await Task.sleep(for: .seconds(1))
      if let step = Palette.shared.step { print("palette: step", step.title, Palette.shared.query, Palette.shared.problem ?? "") }
      for group in Palette.shared.groups(model) { print("palette:", group.title, "→", group.choices.map(\.title).joined(separator: " | ")) }
    }
  }
}
