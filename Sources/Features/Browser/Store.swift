import AppKit
import O2Core
import Observation
import WebKit

/// The pages of every thread. They live on while another thread is open.
@Observable final class BrowserStore {
  static let shared = BrowserStore()

  private var lists: [Destination: [Tab]] = [:]
  private var chosen: [Destination: Tab.ID] = [:]
  /// Goes up when the address field, or the find field, should take the keyboard.
  private(set) var addressRequests = 0
  var findRequests = 0

  func tabs(at place: Destination?) -> [Tab] { place.flatMap { lists[$0] } ?? [] }

  func current(at place: Destination?) -> Tab? {
    let tabs = tabs(at: place)
    return tabs.first { $0.id == place.flatMap { chosen[$0] } } ?? tabs.last
  }

  func current(_ model: AppModel) -> Tab? { current(at: model.destination) }

  /// Whether the panel with the browser is what a person has open.
  static func isInUse(_ model: AppModel) -> Bool {
    model.showsInspector && model.panels.selected?.kind == .browser && canShow(model)
  }

  static func canShow(_ model: AppModel) -> Bool {
    switch model.destination {
    case .thread, .newThread, .page: true
    default: false
    }
  }

  static func project(_ model: AppModel) -> String {
    let ref: Ref? = if case .newThread(let project, _) = model.destination { project } else { model.selectedThread?.projectRef }
    return ref.map { "\($0.server) \($0.id)" } ?? ""
  }

  // MARK: Tabs

  /// The tab to type into, made if there is none.
  @discardableResult func ensureTab(_ model: AppModel) -> Tab? {
    guard model.destination != nil else { return nil }
    return current(model) ?? newTab(model)
  }

  @discardableResult func newTab(_ model: AppModel, isPrivate: Bool = false) -> Tab? {
    guard let place = model.destination else { return nil }
    let tab = Tab(
      place: place, server: model.server ?? model.localServer, project: Self.project(model), preferences: BrowserSettings.shared.values)
    if isPrivate { tab.ownData = .nonPersistent() }
    lists[place, default: []].append(tab)
    chosen[place] = tab.id
    return tab
  }

  func select(_ tab: Tab) { chosen[tab.place] = tab.id }

  /// Opens a page from outside the panel: in the tab that has it, in an empty one, or in a new one.
  func open(_ address: String, _ model: AppModel) {
    if let tab = tabs(at: model.destination).first(where: { $0.url == address }) {
      select(tab)
      return tab.reload()
    }
    let tab = current(model).flatMap { $0.isBlank ? $0 : nil } ?? newTab(model)
    tab?.open(address)
  }

  private func insert(_ tab: Tab, after opener: Tab) {
    var tabs = lists[opener.place] ?? []
    tabs.insert(tab, at: tabs.firstIndex { $0.id == opener.id }.map { $0 + 1 } ?? tabs.endIndex)
    lists[opener.place] = tabs
    tab.opener = opener.id
  }

  private func sibling(of tab: Tab) -> Tab {
    let other = Tab(place: tab.place, server: tab.server, project: tab.project, preferences: BrowserSettings.shared.values)
    other.viewport = tab.viewport
    other.ownData = tab.ownData
    other.appearance = tab.appearance
    insert(other, after: tab)
    return other
  }

  /// A window a page asked for.
  func child(of tab: Tab, isBehind: Bool) -> Tab {
    let child = sibling(of: tab)
    if !isBehind { chosen[tab.place] = child.id }
    return child
  }

  func openBehind(_ address: String, from tab: Tab) { sibling(of: tab).open(address) }

  func close(_ tab: Tab) {
    guard var tabs = lists[tab.place], let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
    let wasChosen = current(at: tab.place)?.id == tab.id
    tabs.remove(at: index)
    tab.release()
    PageWindow.close(tab)
    lists[tab.place] = tabs
    if wasChosen {
      chosen[tab.place] = (tabs.first { $0.id == tab.opener } ?? tabs[safe: max(index - 1, 0)])?.id
    }
    stopForwarding()
  }

  /// T3 gives each page a tab, so ⌘W closes one page. False when only the panel's tab is left to close.
  func closePageBeforePanel(_ model: AppModel) -> Bool {
    guard tabs(at: model.destination).count > 1, let tab = current(model) else { return false }
    close(tab)
    return true
  }

  /// The panel was closed: the addresses stay for when it opens again.
  func release(_ place: Destination) {
    // A page in a window of its own goes on there.
    for tab in tabs(at: place) { if tab.isAlone { tab.hasLostPanel = true } else { tab.release() } }
    stopForwarding()
  }

  /// Ports of another machine are carried only while a page of it is open.
  func stopForwarding() {
    let all = lists.values.flatMap { $0 }
    let open = Set(all.filter { $0.view != nil }.compactMap(\.serverId))
    for server in Set(all.compactMap(\.serverId)).subtracting(open) { Forwards.shared.stop(server) }
  }

  func focusAddress() { addressRequests += 1 }
}
