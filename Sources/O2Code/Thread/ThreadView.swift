import O2Core
import SwiftUI
import T3Kit

/// What stays with a thread while others are read: its text, laid out, and what looks through it.
final class ThreadTools {
  let find = ThreadFind()
  let map = ThreadMap()
  var text: TranscriptView.Coordinator?

  static func of(_ thread: ThreadModel) -> ThreadTools {
    if let made = thread.kept as? ThreadTools { return made }
    let made = ThreadTools()
    thread.kept = made
    return made
  }
}

/// The thread in the main area. Going to another one changes only what differs, since making all of
/// this anew takes several frames.
struct ThreadView: View {
  @Environment(AppModel.self) private var model
  @Environment(Ahead.self) private var ahead: Ahead?
  let thread: ThreadModel
  private var find: ThreadFind { ThreadTools.of(thread).find }
  private var map: ThreadMap { ThreadTools.of(thread).map }
  /// The thread that has been open for a moment. What comes up in it from then on is news and fades in.
  @State private var settled: Ref?

  var body: some View {
    let (find, map) = (find, map)
    GeometryReader { outer in
      let reserve = Column.reserve(for: ahead?.width ?? outer.size.width, showsDetails: model.showsDetails)
      let showsCard = reserve > 0 && ahead?.showsCard(in: outer.size.width) != false
      GeometryReader { inner in
        TranscriptView(thread: thread, insets: insets(inner.safeAreaInsets, belowFind: find.isShown && reserve == 0), reserve: reserve, ahead: ahead?.width, find: find, map: map).id(thread.id)
          .ignoresSafeArea(edges: .vertical)
          .overlay(alignment: .top) { topFade.frame(height: inner.safeAreaInsets.top + 12).offset(y: -inner.safeAreaInsets.top) }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { bottom.padding(.trailing, ahead?.reserve(in: outer.size.width, showsDetails: model.showsDetails) ?? reserve).background { fade } }
      .overlay(alignment: .topTrailing) {
        VStack(spacing: 10) {
          if find.isShown { ThreadFindBar(find: find).id(thread.id) }
          if showsCard, let summary = model.selectedThread { DetailsCard(thread: summary, maxHeight: outer.size.height - 32 - (find.isShown ? 50 : 0)).transition(.asymmetric(insertion: .opacity, removal: ahead?.width == nil ? .identity : .opacity)) }
        }
        .animation(Motion.fade, value: model.showsDetails)
        .animation(ahead?.width == nil ? nil : Motion.fade, value: showsCard)
        .frame(width: Column.card).padding([.top, .trailing], 16)
      }
      .overlay { NewsPanels(thread: thread).id(thread.id) }
      .task(id: thread.id) {
        settled = nil
        try? await Task.sleep(for: .milliseconds(600))
        if !Task.isCancelled { settled = thread.id }
      }
      .overlay(alignment: .leading) { if map.stops.count > 1 { ThreadMapRail(map: map) } }
      .overlay(alignment: .top) { EarlierMessages(thread: thread).id(thread.id).padding(.top, 12).padding(.trailing, reserve) }
      .onChange(of: thread.id, initial: true) { (ThreadFind.front, ThreadMap.front) = (find, map) }
      .onChange(of: thread.detail.isLoaded ? model.wordsToFind[thread.id] : nil, initial: true) { _, words in
        guard let words else { return }
        model.wordsToFind = [:]
        find.query = words
        find.show()
      }
      .overlay {
        if let error = thread.error {
          ContentUnavailableView("Couldn’t Open This Thread", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if !thread.detail.isLoaded {
          ProgressView().controlSize(.small)
        } else if thread.blocks.isEmpty, thread.pending.isEmpty, thread.detail.activeRun == nil {
          ContentUnavailableView("No Messages Yet", systemImage: "bubble", description: Text("Send a message to start the conversation."))
            .padding(.trailing, reserve).allowsHitTesting(false)
        }
      }
    }
    .alert("Edit from Here?", isPresented: .init(get: { model.rewinding != nil }, set: { if !$0 { model.rewinding = nil } }), presenting: model.rewinding) { entry in
      Button(model.canRestoreFiles(thread, to: entry) ? "Keep Files" : "Go Back") { model.rewind(thread, to: entry, restoringFiles: false) }
      if model.canRestoreFiles(thread, to: entry) {
        Button("Restore Files Too", role: .destructive) { model.rewind(thread, to: entry, restoringFiles: true) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { entry in
      Text(
        "The conversation goes back to before this message, and its text returns to the message box."
          + (model.canRestoreFiles(thread, to: entry) ? " Restoring the files also undoes edits you made yourself." : " Files stay as they are."))
    }
  }

  /// Where the find bar lies over the text, there is room above the first message to scroll it clear.
  private func insets(_ safe: EdgeInsets, belowFind: Bool) -> EdgeInsets {
    var insets = safe
    if belowFind { insets.top += 50 }
    return insets
  }

  /// Text fades out behind the composer instead of showing below it.
  private var fade: some View {
    let paper = Color(nsColor: .textBackgroundColor)
    return LinearGradient(stops: [.init(color: paper.opacity(0), location: 0), .init(color: paper, location: 0.6)], startPoint: .top, endPoint: .bottom)
      .ignoresSafeArea().allowsHitTesting(false)
  }

  /// The same under the toolbar, or the title would stand on top of the text.
  private var topFade: some View {
    let paper = Color(nsColor: .textBackgroundColor)
    return LinearGradient(stops: [.init(color: paper, location: 0), .init(color: paper, location: 0.62), .init(color: paper.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
      .allowsHitTesting(false).accessibilityHidden(true)
  }

  private var askingChildId: String? {
    guard thread.pending.isEmpty else { return nil }
    return model.server?.shell.listed.first { $0.id == thread.id.id }?.askingChildId
  }

  private var summaries: [String: ThreadSummary]? { model.server(thread.id.server)?.shell.threads }

  /// What waits below, where it can't be seen.
  private var endWords: String {
    let child = askingChildId.flatMap { summaries?[$0] }
    let queued = thread.detail.queued.count
    return ["Scroll to End", child.map { $0.isSideChat ? "Side chat waiting" : "Subagent waiting" }, queued > 0 ? "\(queued) queued" : nil].compactMap(\.self).joined(separator: " · ")
  }

  private var bottom: some View {
    VStack(alignment: .leading, spacing: 10) {
      if !map.isAtEnd {
        Button { map.goToEnd() } label: { Label(endWords, systemImage: "chevron.down").font(.callout).padding(.horizontal, 2) }
          .buttonStyle(.glass).buttonBorderShape(.capsule).frame(maxWidth: .infinity).transition(.opacity)
      }
      ForEach(thread.pending.prefix(1)) { request in
        RequestCard(thread: thread.id, request: request, waiting: thread.pending.count - 1, takesKeys: true).fadesIn(settled == thread.id).id(request.id)
      }
      if let child = askingChildId.flatMap({ summaries?[$0] }) { ChildRequest(asker: child).fadesIn(settled == thread.id).id(child.id) }
      ForEach(Extensions.app.threadBanners.indices, id: \.self) { Extensions.app.threadBanners[$0](thread).id(thread.id) }
      if StandingLines.isNeeded(thread, summaries?[thread.id.id]) { StandingLines(thread: thread).fadesIn(settled == thread.id).id(thread.id) }
      OfflineCard(server: model.server(thread.id.server))
      MessageBox(isRunning: thread.detail.activeRun != nil)
    }
    .animation(Motion.fade, value: map.isAtEnd)
    .frame(maxWidth: Column.text)
    .padding(.horizontal, Column.margin).padding(.bottom, 16).padding(.top, 8)
    .frame(maxWidth: .infinity)
  }
}

/// The machine has been out of reach for longer than a hiccup.
private struct OfflineCard: View {
  let server: Server?
  @State private var isLong = false

  private var reason: String? { if case .offline(let reason) = server?.status { reason } else { nil } }

  var body: some View {
    ZStack {
      if isLong, let server, let reason {
        HStack(spacing: 10) {
          Image(systemName: "wifi.slash").foregroundStyle(.orange).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text("\(server.name) is offline").fontWeight(.medium)
            Text(reason).font(.callout).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
          }
          Spacer(minLength: 8)
          Button("Try Now") { server.reconnect() }.help("It is also tried every few seconds")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 16)).transition(.opacity)
      }
    }
    .animation(Motion.fade, value: isLong)
    .task(id: reason != nil) {
      isLong = false
      guard reason != nil else { return }
      try? await Task.sleep(for: .seconds(4))
      if !Task.isCancelled { isLong = true }
    }
  }
}

/// What is being fetched above the text, when that takes long enough to wonder about.
private struct EarlierMessages: View {
  let thread: ThreadModel
  @State private var isSlow = false

  var body: some View {
    ZStack {
      if thread.olderProblem != nil {
        HStack(spacing: 8) {
          Label("Couldn’t load earlier messages", systemImage: "exclamationmark.triangle")
          Button("Try Again") { Task { await thread.loadOlder() } }.buttonStyle(.link)
        }
        .help(thread.olderProblem ?? "").modifier(Capsuled())
      } else if isSlow {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Loading earlier messages…").foregroundStyle(.secondary)
        }
        .modifier(Capsuled())
      }
    }
    .animation(Motion.fade, value: isSlow).animation(Motion.fade, value: thread.olderProblem)
    .task(id: thread.isLoadingOlder) {
      guard thread.isLoadingOlder else { return isSlow = false }
      try? await Task.sleep(for: .milliseconds(400))
      if !Task.isCancelled { isSlow = true }
    }
  }

  private struct Capsuled: ViewModifier {
    func body(content: Content) -> some View {
      content.font(.callout).padding(.horizontal, 14).padding(.vertical, 7).glassEffect(.regular, in: .capsule).transition(.opacity)
    }
  }
}

struct NewThreadView: View {
  @Environment(AppModel.self) private var model
  let project: Ref?

  var body: some View {
    VStack(spacing: 14) {
      Spacer()
      headline.padding(.bottom, 6)
      if let group = model.startingGroup {
        HStack(spacing: 6) {
          if let icon = group.icon { ProjectBadge(picture: .icon(icon)) } else { Image(systemName: "square.stack").foregroundStyle(.secondary) }
          Text("In \(group.name)")
          Button("Start Outside the Group", systemImage: "xmark") { model.startingGroup = nil }
            .labelStyle(.iconOnly).buttonStyle(.plain).imageScale(.small).foregroundStyle(.secondary).help("Start outside the group")
        }
        .font(.callout)
      }
      OfflineCard(server: model.server)
      MessageBox(isRunning: false)
      // The box stands a little above the middle, where the eye rests.
      Spacer()
      Spacer().frame(height: 40)
    }
    .frame(maxWidth: Column.text)
    .padding(.horizontal, Column.margin).padding(.bottom, 16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

extension NewThreadView {
  /// As in T3, the name of the project in the question is where another one is chosen.
  private var headline: some View {
    let chosen = model.project(project)
    return VStack(spacing: 8) {
      if chosen?.isScratch == true {
        Text("What should we work on?").font(.largeTitle.weight(.semibold))
        Button("Choose a Project") { model.askToMoveDraft() }.buttonStyle(.link).foregroundStyle(.secondary)
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .firstTextBaseline, spacing: 0) { question(chosen) }
          VStack(spacing: 2) { question(chosen) }
        }
        .font(.largeTitle.weight(.semibold)).lineLimit(1)
        if let start = Extensions.app.commands.first(where: { $0.id == "chat.newWithoutProject" }) {
          Button("or start without a project") { start.run(model) }.buttonStyle(.link).foregroundStyle(.secondary)
        }
      }
    }
  }

  @ViewBuilder private func question(_ chosen: Project?) -> some View {
    Text(chosen == nil ? "What should we build? " : "What should we build in ")
    Button { model.askToMoveDraft() } label: {
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(chosen?.title ?? "Choose a project")
        if chosen != nil { Text("?") }
        // The mark of a menu. A dotted line under the name breaks up at every letter that hangs below it.
        Image(systemName: "chevron.down").font(.title3.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 8)
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain).pointerStyle(.link).help("Choose another project")
    .accessibilityLabel("Project, \(chosen?.title ?? "none")")
  }
}

private struct MessageBox: View {
  let isRunning: Bool

  var body: some View {
    if let composer = Extensions.app.composer { composer(isRunning) } else { Text("This build has no message box.").foregroundStyle(.secondary) }
  }
}
