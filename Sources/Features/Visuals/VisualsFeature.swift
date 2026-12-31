import O2Core
import SwiftUI
import T3Kit

/// What stands inside a thread besides text: pages and apps an agent made, diagrams, formulas and film.
package enum VisualsFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    for kind in [Drawer.Kind.mermaid, .math] {
      app.codeViews[kind.rawValue] = { code, id, _ in drawing(kind, code, id) }
    }
    app.visuals.append { entry, thread in visual(entry, thread) }
    // Before the file viewer, which can't play them.
    app.linkHandlers.insert(Media.handle, at: 0)
    app.playAttachment = Media.play
    app.overlay { ModelKeeper() }
    addStudioSteps(&app)
  }

  private static func drawing(_ kind: Drawer.Kind, _ source: String, _ id: String) -> InlineItem? {
    guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    // Room for a drawing made before, so the thread opens at the size it had.
    let known = [false, true].compactMap { dark -> Double? in
      if case .picture(let picture) = Drawer.shared.done[.init(kind: kind, source: source, isDark: dark)] {
        return picture.size.height * min(1, 720 / max(1, picture.size.width)) + 8
      }
      return nil
    }.first
    return InlineItem(id: id, name: kind == .math ? "Formula" : "Diagram", height: known ?? (kind == .math ? 56 : 160)) { item in
      DrawingView(kind: kind, source: source, item: item)
    }
  }

  static func visual(_ entry: Entry, _ thread: ThreadModel) -> InlineItem? {
    guard case .tool(let tool, _) = entry.content else { return nil }
    if let reference = Render.Reference(entry.visual?["htmlRender"]), Render.isRenderTool(tool) {
      let visual = Visual(reference, in: thread)
      let item = InlineItem(id: "visual:\(entry.id)", name: reference.title, height: visual.height) { _ in VisualView(visual: visual) }
      visual.item = item
      shown.append(Shown(visual: visual))
      return item
    }
    if let reference = App.Reference(entry.visual?["t3McpApp"]), reference.belongs(to: tool) {
      let mcp = McpApp(reference, itemId: entry.id, source: entry.threadId, in: thread)
      let item = InlineItem(id: "visual:\(entry.id)", name: "\(reference.server) app", height: App.defaultHeight) { _ in McpAppView(app: mcp) }
      mcp.item = item
      shown.append(Shown(app: mcp))
      return item
    }
    return nil
  }

  /// What the test steps can reach, without keeping any of it alive.
  struct Shown {
    weak var visual: Visual?
    weak var app: McpApp?
  }
  static var shown: [Shown] = []
}

private struct ModelKeeper: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true).onAppear { Visuals.app = model }
  }
}
