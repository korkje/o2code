import Foundation
import O2Core
import SwiftUI
import T3Kit

extension Notification.Name {
  static let issueStep = Self("o2.issueStep")
}

/// A stand-in for a click in a test run: `issues:<what>:<argument>`.
struct IssueStep {
  let what: String
  let argument: String

  init(_ value: String) {
    let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
    what = parts.first ?? ""
    argument = parts.count > 1 ? parts[1] : ""
  }

  init(_ event: Notification) { self.init(event.object as? String ?? "") }
}

/// What can be asked for from anywhere in the app.
@Observable final class IssuesUI {
  static let shared = IssuesUI()
  var composing = false
  var linking: Issue?
  /// The thread an issue is being linked to, by its address.
  var linkingTo: ThreadSummary?
  var address = ""
}

/// The issues page.
package enum IssuesFeature: FeatureModule {
  /// The issue open on the page.
  static var selected: IssueRef?

  private static func current(_ model: AppModel) -> IssueRef? {
    if model.showsInspector, let panel = model.panels.selected, panel.kind == .issue, let data = try? JSON.parse(panel.value) {
      return IssueRef(data)
    }
    return model.destination == .page(.issues) ? selected : nil
  }

  package static func add(to app: inout Extensions) {
    app.page(.issues) { ListPage() }
    app.panel(.issue) { panel in
      Group {
        if let data = try? JSON.parse(panel.value), let ref = IssueRef(data) {
          Detail(ref: ref).id(ref)
        } else {
          ContentUnavailableView("Invalid Issue", systemImage: Page.issues.symbol, description: Text("Open an issue from the list or a message."))
        }
      }
    }
    app.detailRows.append(DetailRow("issues", in: .git, order: 25, item: .branch) { LinkedIssues(thread: $0).id($0.ref) })
    app.overlay { IssuesBackground() }
    app.linkHandlers.append { url, model in
      let thread = model.selectedThread
      // Beside a thread, only its own machine's projects can read the link.
      let servers = model.servers.filter { thread == nil || $0.id == thread?.serverId }
      let found = servers.lazy.compactMap { server in
        IssueLinks.resolve(
          url, projects: IssueList.projects([server]), preferred: thread?.projectId, trackers: Tracking.shared.connections[server.id])
      }.first
      guard let found, model.server(found.server).flatMap(Tracking.shared.abilities)?.issues == true else { return false }
      model.show(Panel(.issue, found.panelValue, title: Known.shared[found]?.displayKey ?? "#\(found.key)"))
      return true
    }
    app.commands.append(AppCommand("issues.open", "Issues", symbol: Page.issues.symbol, menu: .go) { $0.destination = .page(.issues) })
    app.commands.append(AppCommand("issues.new", "New Issue…", symbol: "square.and.pencil", menu: .file,
                                   isAvailable: { !$0.servers.isEmpty }) { _ in IssuesUI.shared.composing = true })
    app.commands.append(AppCommand("issue.copyLink", "Copy Issue Link", symbol: "link", menu: .edit,
                                   isAvailable: { current($0).flatMap { Known.shared[$0] } != nil }) { model in
      if let url = current(model).flatMap({ Known.shared[$0] })?.url { model.copy(url) }
    })
    app.commands.append(AppCommand("issue.link", "Link Issue…", symbol: Page.issues.symbol, menu: .thread, group: 42,
                                   isAvailable: { $0.selectedThread != nil }) { model in
      IssuesUI.shared.address = ""
      IssuesUI.shared.linkingTo = model.selectedThread
    })
    app.openLinks.append { model in current(model).flatMap { Known.shared[$0] }?.url }
    addStudioSteps(to: &app)
  }
}
