import O2Core
import SwiftUI

/// One thread in a window of its own, to keep an eye on beside the main window.
enum ThreadWindow {
  static func show(_ ref: Ref, _ model: AppModel) {
    SideWindow.show("thread \(ref.saved)", size: NSSize(width: 560, height: 720)) { ThreadWindowView(ref: ref).environment(model) }
  }

  static func close(_ ref: Ref) { SideWindow.close("thread \(ref.saved)") }
}

private struct ThreadWindowView: View {
  @Environment(AppModel.self) private var model
  let ref: Ref

  var body: some View {
    let thread = model.server(ref.server)?.shell.threads[ref.id]
    SideThreadView(ref: ref, isAlone: true)
      .frame(minWidth: 380, minHeight: 320)
      .navigationTitle(thread?.title ?? "Thread")
      .navigationSubtitle(model.project(thread?.projectRef)?.title ?? "")
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Button("Back to the Main Window", systemImage: "macwindow.on.rectangle") {
            model.destination = .thread(ref)
            ThreadWindow.close(ref)
          }
          .help("Show in the main window")
        }
      }
  }
}
