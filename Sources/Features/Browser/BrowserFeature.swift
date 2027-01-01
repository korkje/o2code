import AppKit
import O2Core
import SwiftUI

/// Web pages beside a thread.
package enum BrowserFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.closesWithin[.browser] = { BrowserStore.shared.closePageBeforePanel($0) }
    app.panel(.browser) { BrowserPanel(panel: $0) }
    app.commands += Actions.commands
    app.settingsEntries += [
      ("Open web links in", "default browser panel"), ("Search with", "address field engine duckduckgo google"),
      ("New tab size", "viewport device phone"), ("New tab zoom", ""), ("New tab appearance", "dark light"),
      ("Clear website data", "cookies sign-ins cache history recent pages"),
    ].map { SettingsEntry(id: "browser " + $0.0, title: $0.0, pane: "browser", section: "Browser", terms: $0.1) }
    app.settings.append(SettingsPane("browser", title: "Browser", symbol: "globe", order: 60) { BrowserSettingsPane() })
    app.linkHandlers.append(Links.handle)
    app.overlay { PanelWatcher() }
    app.overlay { HereFinder() }
    app.detailRows.append(DetailRow("servers", in: .servers, order: 10, item: .servers) { ServerRows(thread: $0).id($0.ref) })
    addStudioSteps(to: &app)
  }
}

/// Where a web link goes (T3's browserLinkTarget.ts and useOpenInSystemBrowser.ts).
enum Links {
  enum Target: Equatable {
    case panel, defaultBrowser
    /// Another machine's localhost, which only reaches the default browser through the tunnel.
    case carried
  }

  static func target(_ url: WebURL, opensHere: Bool, isModified: Bool, canOpenHere: Bool, isThisMac: Bool) -> Target {
    if opensHere, !isModified, canOpenHere { return .panel }
    return !isThisMac && Hosts.isThisMachine(url.hostname) ? .carried : .defaultBrowser
  }

  static func handle(_ link: URL, _ model: AppModel) -> Bool {
    guard ["http", "https"].contains(link.scheme?.lowercased() ?? ""), let url = WebURL(link.absoluteString) else { return false }
    let event = NSApp.currentEvent
    let isMiddle = event.map { [.otherMouseDown, .otherMouseUp].contains($0.type) } ?? false
    let isModified = isMiddle || event?.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control]) == false
    let server = model.server
    switch target(
      url, opensHere: BrowserSettings.shared.values.opensLinksHere, isModified: isModified, canOpenHere: Actions.canAttach(model),
      isThisMac: server?.isThisMac ?? true)
    {
    case .panel:
      Actions.open(url.href, on: model)
    case .carried:
      // The port stays carried while the app runs, which the default browser may need for as long.
      Actions.openExternally(url.href, on: server) { model.problem = $0 }
    case .defaultBrowser:
      return false
    }
    return true
  }
}

/// Lets go of a thread's pages once its browser panel is closed.
private struct PanelWatcher: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    Color.clear.frame(width: 0, height: 0)
      .onChange(of: model.panels.open.contains { $0.kind == .browser }) { _, isOpen in
        if !isOpen, let place = model.destination { BrowserStore.shared.release(place) }
      }
      .accessibilityHidden(true)
  }
}
