import AppKit
import O2Core
import SwiftUI
import T3Kit

/// What doesn't fit in a thread's row, shown beside it while the pointer rests there.
struct ThreadCard: View {
  let thread: ThreadSummary
  let project: Project?
  let picture: ProjectPicture
  let agent: Agent?
  let earlierAgents: [String]
  let machine: String?
  let terminals: Int

  static func terminals(_ count: Int) -> String { count == 1 ? "1 terminal process running" : "\(count) terminal processes running" }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(thread.title).font(.headline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
        if let project { line(project.title) { ProjectBadge(picture: picture).scaleEffect(0.9) } }
        if let machine { line(machine) { Image(systemName: "desktopcomputer") } }
        if let branch = thread.branch { line(branch) { Image(systemName: "arrow.triangle.branch") } }
        if let current = Checkouts.shared.mismatch(thread) {
          line("The project is on \(current) now", lines: 2) { Image(systemName: "exclamationmark.circle") }.foregroundStyle(.orange)
        }
        if let worktree = thread.worktree { line((worktree as NSString).abbreviatingWithTildeInPath) { Image(systemName: "folder") } }
        if let choice = thread.model {
          let model = agent?.models.first { $0.id == choice.model }?.name ?? choice.model
          line([model, agent?.name].compactMap(\.self).joined(separator: " · ")) { AgentMark(driver: agent?.driver ?? choice.agentId, name: "") }
        }
        if !earlierAgents.isEmpty { line("Handed off from " + earlierAgents.formatted()) { Image(systemName: "arrow.left.arrow.right") } }
        if terminals > 0 { line(Self.terminals(terminals)) { Image(systemName: "terminal") } }
        ForEach(thread.issues.prefix(4), id: \.url) { issue in line("\(issue.key) \(issue.title)") { Image(systemName: "smallcircle.filled.circle") } }
        line("Last message " + thread.lastMessageAt.formatted(.relative(presentation: .named))) { Image(systemName: "clock") }
        if thread.status == .failed || thread.status == .limited {
          line(thread.error ?? (thread.status == .limited ? "Usage limit reached" : "Something went wrong"), lines: 4) {
            Image(systemName: "exclamationmark.triangle")
          }
          .foregroundStyle(thread.status == .limited ? .orange : .red)
        }
      }
      .foregroundStyle(.secondary)
      if !thread.pullRequests.isEmpty {
        Divider()
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
          ForEach(thread.pullRequests.prefix(6), id: \.url) { request in
            line("#\(request.number) \(request.title ?? request.repository)") {
              PullRequestIcon(size: 12).foregroundStyle(PullRequestMark.color([request]))
            }
          }
          if thread.pullRequests.count > 6 { line("and \(thread.pullRequests.count - 6) more") { Color.clear.frame(width: 1, height: 1) } }
        }
        .foregroundStyle(.secondary)
      }
    }
    .font(.callout).padding(14).frame(width: 300, alignment: .leading)
  }

  private func line(_ text: String, lines: Int = 1, @ViewBuilder icon: () -> some View) -> some View {
    GridRow {
      icon().frame(width: 16).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
      Text(text).lineLimit(lines).truncationMode(.middle)
    }
  }
}

/// The pull requests of a thread, small enough for its row. A click opens the one, or the list of them.
struct PullRequestMark: View {
  let requests: [LinkedPullRequest]
  /// Grey, for a thread that is done with.
  var isQuiet = false

  var body: some View {
    HStack(spacing: 2) {
      PullRequestIcon(size: 11)
      Text(requests.count == 1 ? "\(requests[0].number)" : "×\(requests.count)").monospacedDigit()
    }
    .foregroundStyle(isQuiet ? .secondary : Self.color(requests)).fixedSize()
    .accessibilityElement().accessibilityLabel(requests.count == 1 ? "Pull request \(requests[0].number), \(Self.state(requests[0]))" : "\(requests.count) pull requests")
  }

  static func color(_ requests: [LinkedPullRequest]) -> Color {
    let states = requests.compactMap(\.state)
    if requests.contains(where: { $0.state == .open && !$0.isDraft }) { return .softGreen }
    if states.isEmpty || states.contains(.open) { return .secondary }
    return states.contains(.merged) ? .softPurple : .softRed
  }

  private static func state(_ request: LinkedPullRequest) -> String {
    request.isDraft && request.state == .open ? "draft" : request.state?.rawValue ?? "state unknown"
  }
}

/// Opens the card of the row under the pointer. It waits until the pointer rests, fades in and out, and
/// follows from row to row at once when one is open or was a moment ago. A click, a scroll or a key sends
/// it away, also before it has opened. It never takes the keyboard.
struct CardOnHover: NSViewRepresentable {
  let isHovered: Bool
  /// Asks for what the card wants to know, while the pointer comes to rest.
  let prepare: () async -> Void
  let card: () -> ThreadCard

  /// Where the card points to.
  final class Anchor: NSView {
    var card: (() -> ThreadCard)?
    var prepare: () async -> Void = {}
    /// As if the pointer rested here.
    func studio() { if let card { Hovering.shared.rest(on: self, card) } }
    static var isShown: Bool { Hovering.shared.isShown }
  }

  func makeNSView(context: Context) -> Anchor { Anchor() }

  func updateNSView(_ view: Anchor, context: Context) {
    (view.card, view.prepare) = (card, prepare)
    if isHovered { Hovering.shared.rest(on: view, card) } else { Hovering.shared.leave(view) }
  }

  static func dismantleNSView(_ view: Anchor, coordinator: ()) { Hovering.shared.leave(view) }

  private final class Hovering {
    static let shared = Hovering()
    /// The card in view. Each opening has its own, since one that still fades out can't open again.
    private var popover: NSPopover?
    var isShown: Bool { popover?.isShown == true }
    private var resting = Resting()
    private weak var view: NSView?
    private var waiting: Task<Void, Never>?
    private var monitor: Any?
    /// The row whose card was sent away with a click or a scroll. It stays away until the pointer leaves.
    private weak var dismissed: NSView?

    func rest(on view: Anchor, _ card: @escaping () -> ThreadCard) {
      guard self.view !== view, dismissed !== view else { return }
      waiting?.cancel()
      guard resting.mayOpen(at: NSEvent.mouseLocation) else {
        dismissed = view
        return close()
      }
      self.view = view
      Task { await view.prepare() }
      if monitor == nil {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
          self?.dismiss()
          return event
        }
      }
      waiting = Task { [weak self] in
        let isFollowing = self.map { $0.resting.isFollowing(isOpen: $0.popover != nil, at: .now) } ?? false
        try? await Task.sleep(for: .milliseconds(isFollowing ? 60 : 350))
        // Passing through is not resting.
        var place: CGPoint
        repeat {
          place = NSEvent.mouseLocation
          if !isFollowing { try? await Task.sleep(for: .milliseconds(100)) }
        } while !Task.isCancelled && !isFollowing && !Resting.isStill(from: place, to: NSEvent.mouseLocation)
        guard let self, !Task.isCancelled, self.view === view, view.window != nil, NSEvent.pressedMouseButtons == 0 else { return }
        let popover = popover ?? NSPopover()
        // From row to row it is the same card that slides along with other words.
        let host: NSHostingController<ThreadCard>
        if let shown = popover.contentViewController as? NSHostingController<ThreadCard> {
          host = shown
          host.rootView = card()
        } else {
          host = NSHostingController(rootView: card())
          // What is asked for late still fits.
          host.sizingOptions = .preferredContentSize
          popover.contentViewController = host
        }
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.behavior = .applicationDefined
        self.popover = popover
        popover.contentSize = host.view.fittingSize
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxX)
      }
    }

    func leave(_ view: NSView) {
      if dismissed === view { dismissed = nil }
      guard self.view === view else { return }
      self.view = nil
      waiting?.cancel()
      waiting = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(120))
        if !Task.isCancelled { self?.close() }
      }
    }

    private func dismiss() {
      dismissed = view
      view = nil
      waiting?.cancel()
      close()
      resting.sendAway(at: NSEvent.mouseLocation)
    }

    private func close() {
      if let popover {
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.close()
        resting.close(at: .now)
      }
      popover = nil
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }
  }
}
