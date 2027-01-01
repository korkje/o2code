import O2Core
import SwiftUI

/// A page in a window of its own, which can stay on top while the thread, or another app, is in front.
enum PageWindow {
  private static func name(_ tab: Tab) -> String { "page \(tab.id)" }

  static func show(_ tab: Tab, _ model: AppModel) {
    tab.isAlone = true
    SideWindow.show(name(tab), size: NSSize(width: 900, height: 640)) {
      tab.isAlone = false
      // With its panel gone, nothing shows it anymore.
      if tab.hasLostPanel {
        tab.release()
        BrowserStore.shared.stopForwarding()
      }
    } content: {
      PageWindowView(tab: tab).environment(model)
    }
  }

  static func close(_ tab: Tab) { SideWindow.close(name(tab)) }
  static func keepOnTop(_ tab: Tab, _ stays: Bool) { SideWindow.keepOnTop(name(tab), stays) }
}

private struct PageWindowView: View {
  let tab: Tab
  @State private var staysOnTop = false

  var body: some View {
    PageColumn(tab: tab)
      .frame(minWidth: 360, minHeight: 240)
      .navigationTitle(tab.label)
      .toolbar {
        ToolbarItemGroup(placement: .primaryAction) {
          Toggle("Keep on Top", systemImage: staysOnTop ? "pin.fill" : "pin", isOn: $staysOnTop).help("Keep above other windows, also over a full-screen app")
          Button("Back to the Main Window", systemImage: "macwindow.on.rectangle") { PageWindow.close(tab) }.help("Show in the inspector again")
        }
      }
      .onChange(of: staysOnTop) { PageWindow.keepOnTop(tab, staysOnTop) }
  }
}
