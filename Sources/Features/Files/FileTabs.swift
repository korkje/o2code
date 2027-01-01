import AppKit
import Observation
import O2Core

/// Which file tab of each thread is the one a glance replaces, and what opening a file does to the tabs.
@Observable final class FileTabs {
  static let shared = FileTabs()
  /// The preview tab of each thread or page, at most one each.
  private(set) var previews: [Destination: Panel.ID] = [:]

  /// T3's `openFile`: the lone Files tab gives way, a preview takes the preview's place, and a kept file stays one.
  static func opened(_ panel: Panel, in open: [Panel], preview: Bool, previewId: Panel.ID?) -> (open: [Panel], previewId: Panel.ID?) {
    var open = open.filter { $0.kind != .files }
    let known = open.firstIndex { $0.id == panel.id }
    let isPreview = preview && (known == nil || previewId == panel.id)
    // The tab that was a preview, if it is still there.
    let previous = open.firstIndex { $0.id == previewId }
    if let known {
      open[known] = panel
    } else if isPreview, let previous {
      open[previous] = panel
    } else {
      open.append(panel)
    }
    if isPreview { return (open, panel.id) }
    return (open, previewId == panel.id || previous == nil ? nil : previewId)
  }

  func isPreview(_ id: Panel.ID, at place: Destination?) -> Bool {
    place.map { previews[$0] == id } ?? false
  }

  func keep(_ id: Panel.ID, at place: Destination?) {
    if let place, previews[place] == id { previews[place] = nil }
  }

  func open(_ panel: Panel, preview: Bool, in model: AppModel) {
    guard let place = model.destination else { return }
    let next = Self.opened(panel, in: model.panels.open, preview: preview, previewId: previews[place])
    previews[place] = next.previewId
    model.panels.open = next.open
    // Selects it, shows the panel and hands it the keyboard.
    model.show(panel)
  }
}
