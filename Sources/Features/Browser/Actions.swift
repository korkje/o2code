import AppKit
import O2Core
import WebKit

/// What can be done with a page, for the panel's menu and the menu bar alike.
enum Actions {
  static func hasPage(_ model: AppModel) -> Bool {
    BrowserStore.isInUse(model) && BrowserStore.shared.current(model).map { $0.url != nil } == true
  }

  static func canAttach(_ model: AppModel) -> Bool {
    switch model.destination {
    case .thread, .newThread(.some, _): true
    default: false
    }
  }

  static func open(_ address: String, on model: AppModel) {
    if !BrowserStore.isInUse(model) { model.show(Panel(.browser)) }
    BrowserStore.shared.open(address, model)
  }

  static func toggle(_ model: AppModel) {
    if BrowserStore.isInUse(model) {
      model.showsInspector = false
    } else {
      model.show(Panel(.browser))
      BrowserStore.shared.ensureTab(model)
      if BrowserStore.shared.current(model)?.url == nil { BrowserStore.shared.focusAddress() }
    }
  }

  static func zoom(_ model: AppModel, by steps: Int) {
    if let tab = BrowserStore.shared.current(model) { zoom(tab, by: steps) }
  }

  static func zoom(_ tab: Tab, by steps: Int) {
    tab.zoom = steps == 0 ? 1 : Viewport.zoom(tab.zoom, by: steps)
  }

  static func find(_ model: AppModel) { if let tab = BrowserStore.shared.current(model) { find(tab) } }

  static func find(_ tab: Tab) {
    guard tab.url != nil else { return }
    tab.isFinding = true
    BrowserStore.shared.findRequests += 1
  }

  static func annotate(_ model: AppModel, _ tab: Tab? = nil) {
    guard canAttach(model), let tab = tab ?? BrowserStore.shared.current(model), tab.view != nil, tab.failure == nil else { return }
    if tab.marking != nil { tab.endMarking() } else { tab.marking = Marking(tab) }
  }

  static func attachPicture(_ model: AppModel, _ tab: Tab? = nil) {
    guard canAttach(model), let tab = tab ?? BrowserStore.shared.current(model), tab.view != nil, tab.failure == nil else { return }
    Task {
      do {
        let id = UUID().uuidString.lowercased()
        try await Pictures.attach(try await tab.picture(), named: "page-\(id.prefix(8))", id: id, to: model, on: tab.server)
      } catch {
        tab.notice = "The picture wasn’t added. \(error.localizedDescription)"
      }
    }
  }

  /// The default browser. Another machine's localhost is carried here first: this Mac's own would
  /// be the wrong one.
  static func openExternally(_ tab: Tab) {
    guard let url = tab.url else { return }
    openExternally(url, on: tab.server) { tab.notice = $0 }
  }

  static func openExternally(_ address: String, on server: Server?, failed: @escaping (String) -> Void) {
    guard let parsed = WebURL(address) else { return }
    Task {
      do {
        let target = try await Forwards.shared.address(for: parsed, on: server)
        guard let url = URL(string: target.href) else { return }
        if AppModel.isStudio { print("browser: would open \(url.absoluteString) in the default browser") } else { NSWorkspace.shared.open(url) }
      } catch {
        failed("localhost:\(parsed.effectivePort) runs on another machine and couldn’t be reached. \(error.localizedDescription)")
      }
    }
  }

  static func copyAddress(_ tab: Tab) {
    guard let url = tab.url else { return }
    // A test run leaves the person's clipboard alone.
    if AppModel.isStudio { return print("browser: would copy \(url)") }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url, forType: .string)
  }

  /// WebKit's inspector has no public way in, so this asks for it and says how else when it can't.
  static func inspect(_ tab: Tab) {
    let help = "Right-click the page and choose Inspect Element."
    let key = NSSelectorFromString("_inspector")
    guard let view = tab.view, view.responds(to: key), let inspector = view.perform(key)?.takeUnretainedValue() as? NSObject,
      inspector.responds(to: NSSelectorFromString("show")), inspector.responds(to: NSSelectorFromString("isVisible"))
    else { return tab.notice = help }
    // It is a window of its own, which a test run does not open.
    if AppModel.isStudio { return print("browser: the web inspector would open") }
    if inspector.value(forKey: "isVisible") as? Bool == true {
      inspector.perform(NSSelectorFromString("close"))
    } else {
      inspector.perform(NSSelectorFromString("show"))
      if inspector.responds(to: NSSelectorFromString("detach")) { inspector.perform(NSSelectorFromString("detach")) }
    }
  }

  // MARK: Commands, under T3's ids where T3 has one

  static var commands: [AppCommand] {
    func command(
      _ id: String, _ title: String, _ symbol: String, group: Int, key: AppCommand.Shortcut? = nil,
      when: ((AppModel) -> Bool)? = nil, run: @escaping (AppModel, Tab) -> Void
    ) -> AppCommand {
      AppCommand(id, title, symbol: symbol, menu: .view, group: group, shortcut: key, isAvailable: when ?? { hasPage($0) }) { model in
        if let tab = BrowserStore.shared.current(model) { run(model, tab) }
      }
    }
    return [
      AppCommand(
        "preview.toggle", title: { BrowserStore.isInUse($0) ? "Hide Browser" : "Show Browser" }, symbol: "globe", menu: .view, group: 5,
        shortcut: .init("j", [.command, .shift]), isAvailable: { BrowserStore.canShow($0) }, run: { toggle($0) }),
      command("preview.focusUrl", "Open Location…", "character.cursor.ibeam", group: 5, key: .init("l"), when: { BrowserStore.isInUse($0) }) { _, _ in
        BrowserStore.shared.focusAddress()
      },
      command("browser.newTab", "New Browser Tab", "plus", group: 5, when: { BrowserStore.isInUse($0) }) { model, _ in
        BrowserStore.shared.newTab(model)
        BrowserStore.shared.focusAddress()
      },
      command("browser.newPrivateTab", "New Private Browser Tab", "eyeglasses", group: 5, when: { BrowserStore.isInUse($0) }) { model, _ in
        BrowserStore.shared.newTab(model, isPrivate: true)
        BrowserStore.shared.focusAddress()
      },
      command("browser.popout", "Open Page in New Window", "macwindow.badge.plus", group: 5) { model, tab in PageWindow.show(tab, model) },
      command("preview.refresh", "Reload Page", "arrow.clockwise", group: 6, key: .init("r")) { _, tab in tab.reload() },
      command("browser.hardReload", "Reload Ignoring Cache", "arrow.clockwise.circle", group: 6) { _, tab in tab.reload(fromOrigin: true) },
      command("browser.back", "Page Back", "chevron.backward", group: 6, when: { BrowserStore.isInUse($0) && BrowserStore.shared.current($0)?.canGoBack == true }) {
        _, tab in tab.goBack()
      },
      command("browser.forward", "Page Forward", "chevron.forward", group: 6, when: { BrowserStore.isInUse($0) && BrowserStore.shared.current($0)?.canGoForward == true }) {
        _, tab in tab.goForward()
      },
      command("preview.zoomIn", "Zoom Page In", "plus.magnifyingglass", group: 7, key: .init("=")) { model, _ in zoom(model, by: 1) },
      command("preview.zoomOut", "Zoom Page Out", "minus.magnifyingglass", group: 7, key: .init("-")) { model, _ in zoom(model, by: -1) },
      command("preview.resetZoom", "Actual Page Size", "1.magnifyingglass", group: 7, key: .init("0")) { model, _ in zoom(model, by: 0) },
      command("preview.find", "Find on Page…", "text.magnifyingglass", group: 7, key: .init("f")) { model, _ in find(model) },
      command("browser.annotate", "Annotate Page", "cursorarrow.rays", group: 8, when: { hasPage($0) && canAttach($0) }) { model, _ in annotate(model) },
      command("browser.screenshot", "Add Page Picture to Message", "camera", group: 8, when: { hasPage($0) && canAttach($0) }) {
        model, _ in attachPicture(model)
      },
      command("browser.openExternally", "Open Page in Default Browser", "safari", group: 8) { _, tab in openExternally(tab) },
      command("browser.copyAddress", "Copy Page Address", "doc.on.doc", group: 8) { _, tab in copyAddress(tab) },
      command("browser.inspector", "Web Inspector", "ladybug", group: 8) { _, tab in inspect(tab) },
    ]
  }
}
