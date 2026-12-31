import O2Core

/// The command palette, search across threads, and quick open.
package enum PaletteFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.overlay { PaletteOverlay() }
    app.commands += [
      AppCommand("commandPalette.toggle", "Search Everything…", symbol: "magnifyingglass", menu: .go, group: 3, shortcut: .init("k")) { _ in Palette.shared.toggle(.everything) },
      AppCommand("filePicker.toggle", "Open File…", symbol: "doc.text.magnifyingglass", menu: .go, group: 3, shortcut: .init("p"), isAvailable: { $0.folder != nil }) { _ in Palette.shared.toggle(.files) },
    ]
    app.studioSteps["palette"] = { value, _, model in
      Palette.shared.query = value
      try? await Task.sleep(for: .seconds(1))
      for group in Palette.shared.groups(model) { print("palette:", group.title, "→", group.choices.map(\.title).joined(separator: " | ")) }
    }
  }
}
