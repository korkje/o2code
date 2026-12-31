import O2Core
import SwiftUI

/// What stands inside a thread besides text: pages and apps an agent made, diagrams, formulas and film.
package enum VisualsFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.codeViews["mermaid"] = { code, id, _ in
      InlineItem(id: id, name: "Diagram", height: 120) { _ in Text(code).frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary) }
    }
  }
}
