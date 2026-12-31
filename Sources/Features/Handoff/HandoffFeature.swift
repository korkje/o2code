import O2Core
import SwiftUI

/// Moves a thread to another machine.
package enum HandoffFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.overlay { HandoffBackground() }
    app.threadBanner { HandoffBanner(thread: $0).id($0.id) }
    app.detailRows.append(DetailRow("handoff", in: .machine, order: 30) { MoveRow(thread: $0).id($0.ref) })
    // T3's name and words for it, from the thread's menu.
    app.commands.append(AppCommand(
      "continue-elsewhere", "Continue on Another Machine…", symbol: "laptopcomputer.and.arrow.down", menu: .thread, group: 2,
      isAvailable: { HandoffStore.shared.movable($0) != nil }) { model in
        if let thread = HandoffStore.shared.movable(model) { HandoffStore.shared.ask(thread) }
      })
    addStudioSteps(to: &app)
  }
}
