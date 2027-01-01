import O2Core
import SwiftUI
import T3Kit

/// Opens the panel on the right when there is something new to look at, for those who asked for that.
/// What the person opened, closed or chose during the turn stays as they left it.
struct NewsPanels: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadModel
  @State private var rules = NewsRules()
  /// The panel as the turn found it, or as this left it.
  @State private var left: PanelSet?

  private var news: NewsRules.News? {
    guard thread.detail.isLoaded, let summary = model.thread(thread.id) else { return nil }
    let last = thread.detail.runs.values.filter { !$0.isQueued }.max { $0.ordinal < $1.ordinal }
    let completed = last?.status == "completed" ? last?.id : nil
    let changes = thread.detail.entries.last { entry in
      if case .checkpoint = entry.content { entry.runId == completed } else { false }
    }
    var files: [Entry.File]?
    if completed != nil, case .checkpoint(let found) = changes?.content { files = found }
    return .init(
      agents: Set(model.children(of: thread.id, areSideChats: false).filter { [.working, .waiting, .approval, .question].contains($0.status) }.map(\.id)),
      pullRequests: summary.pullRequests, run: thread.detail.activeRun?.id, completed: completed, changes: files)
  }

  var body: some View {
    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
      .onChange(of: thread.detail.activeRun?.id, initial: true) { _, run in if run != nil || left == nil { left = model.panels } }
      .onChange(of: news, initial: true) { _, news in
        guard let news, let offer = rules.offer(news), Choices.shared.opensNews, model.hasRoomBeside, model.panels == left,
          model.destination == .thread(thread.id)
        else { return }
        show(offer)
      }
  }

  private func show(_ offer: NewsOffer) {
    // A side chat may be in the middle of a sentence.
    if model.showsInspector, model.panels.selected?.kind == .thread { return }
    let panel: Panel? = switch offer {
    case .subagents: Panel(.subagents)
    case .pullRequest(let request): URL(string: request.url).flatMap { Extensions.app.pullRequestPanel?($0, model) }
    case .changes: .branchChanges
    }
    guard let panel else { return }
    withAnimation(.snappy(duration: 0.25)) { model.show(panel) }
    // It came on its own, so the keyboard stays where it is.
    model.askedFor = nil
    left = model.panels
  }
}
