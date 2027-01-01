import O2Core
import SwiftUI
import T3Kit

/// The details card's agents and relatives of a thread: where it came from, who works for it now,
/// and who did before (T3's ThreadRelationshipsControl).
struct LineageRows: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  @State private var showsPrevious = false
  @State private var limit = Self.page
  /// The agent's process, while it is there to let go of.
  @State private var sessions: [String] = []
  @State private var isBusy = false

  private static let page = 8

  var body: some View {
    let subagents = model.children(of: thread.ref, areSideChats: false)
    let active = subagents.filter(\.isAtWork)
    let previous = subagents.filter { !$0.isAtWork }
    let origin = (thread.forkedFromId ?? (thread.isChild ? thread.parentId : nil)).flatMap { model.server(thread.serverId)?.shell.threads[$0] }
    let forks = model.forks(of: thread)
    // Always there, so it can look for the session.
    VStack(alignment: .leading, spacing: 2) {
      if !subagents.isEmpty || origin != nil || !forks.isEmpty {
        heading(running: active.count { $0.status == .working }, hasSubagents: !subagents.isEmpty)
        if let origin { originRow(origin) }
        ForEach(forks) { fork in
          RelativeRow(thread: fork, opensBeside: false) { Image(systemName: "arrow.triangle.branch") }
        }
        ForEach(active) { agent in RelativeRow(thread: agent, opensBeside: true) { mark(agent) } }
        if !previous.isEmpty {
          Button { withAnimation(Motion.fold) { showsPrevious.toggle() } } label: {
            HStack {
              Label("Previous Agents", systemImage: "person.2")
              Spacer(minLength: 4)
              Text("\(previous.count)").foregroundStyle(.secondary).monospacedDigit()
              Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary).rotationEffect(.degrees(showsPrevious ? 90 : 0)).frame(width: 14)
            }
            .contentShape(.rect)
          }
          .accessibilityValue(showsPrevious ? "Expanded" : "Collapsed")
          if showsPrevious {
            ForEach(previous.prefix(limit)) { agent in RelativeRow(thread: agent, opensBeside: true) { mark(agent) } }
            if previous.count > limit {
              Button { limit += Self.page } label: {
                Text("Show \(min(Self.page, previous.count - limit)) More").foregroundStyle(.secondary).padding(.leading, 26)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            }
          }
        }
      }
    }
    .task(id: Asked(connection: connection.map(ObjectIdentifier.init), status: thread.status)) {
      guard let connection,
        let found = try? await connection.call(
          "orchestration.getThreadProjection", ["threadId": .string(thread.id), "fields": ["providerSessions", "providerThreads"]])
      else { return }
      if !Task.isCancelled { sessions = AgentSession.toLetGo(of: found) }
    }
  }

  private struct Asked: Hashable {
    var connection: ObjectIdentifier?
    var status: ThreadSummary.Status
  }

  private var connection: Connection? { model.server(thread.serverId)?.connection }

  private func heading(running: Int, hasSubagents: Bool) -> some View {
    let isOpen = model.showsInspector && model.panels.selected?.kind == .subagents
    return CardHeading(running > 0 ? "Lineage · \(running) running" : "Lineage") {
      if hasSubagents {
        Button(isOpen ? "Close Inspector" : "Open Subagents in Inspector", systemImage: "sidebar.right") {
          if isOpen { model.showsInspector = false } else { model.show(Panel(.subagents)) }
        }
        .help(isOpen ? "Close the inspector" : "Open the subagents in the inspector")
      }
      if !sessions.isEmpty {
        Menu("More", systemImage: "ellipsis") {
          Button("Disconnect Agent Session", systemImage: "powerplug") { disconnect() }
        }
        .disabled(isBusy).help("More")
      }
    }
  }

  private func mark(_ agent: ThreadSummary) -> some View {
    let found = model.server(agent.serverId)?.agent(agent.model?.agentId)
    return AgentMark(driver: found?.driver ?? agent.model?.agentId ?? "", name: found?.name ?? "")
  }

  @ViewBuilder private func originRow(_ origin: ThreadSummary) -> some View {
    HStack(spacing: 0) {
      RelativeRow(thread: origin, opensBeside: false) { Image(systemName: "arrow.turn.left.up") }
      if thread.forkedFromId == origin.id {
        let run = model.openThread?.id == thread.ref ? model.openThread?.detail.runToMergeBack : nil
        Button("Merge Back", systemImage: "arrow.triangle.merge") { mergeBack(into: origin, run: run) }
          .labelStyle(.iconOnly).disabled(run == nil || isBusy)
          .help(run == nil ? "Finish a turn here before merging it back" : "Merge this conversation back into “\(origin.title)”")
      }
    }
  }

  private func mergeBack(into origin: ThreadSummary, run: Run?) {
    guard let run else { return }
    isBusy = true
    Task {
      defer { isBusy = false }
      if await model.perform(.mergeBack(threadId: thread.id, into: origin.id, runId: run.id), on: model.server(thread.serverId)) {
        model.destination = .thread(origin.ref)
      }
    }
  }

  private func disconnect() {
    isBusy = true
    Task {
      defer { isBusy = false }
      for session in sessions {
        guard await model.perform(.disconnect(threadId: thread.id, sessionId: session), on: model.server(thread.serverId)) else { return }
      }
      sessions = []
    }
  }
}

/// The side chats of a thread, once it has some.
struct SideChatRows: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  @State private var limit = 8

  var body: some View {
    let chats = model.children(of: thread.ref, areSideChats: true)
    let running = chats.count { $0.status == .working }
    if !chats.isEmpty {
      CardHeading(running > 0 ? "Side Chats · \(running) running" : "Side Chats") {
        Button("New Side Chat", systemImage: "plus") { model.startSideChat() }.help("New side chat")
      }
      ForEach(chats.prefix(limit)) { chat in RelativeRow(thread: chat, opensBeside: true) { Image(systemName: "bubble.left.and.bubble.right") } }
      if chats.count > limit {
        Button { limit += 8 } label: {
          Text("Show \(min(8, chats.count - limit)) More").foregroundStyle(.secondary).padding(.leading, 26).frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }
}

/// One other thread: its name, and how it is doing.
struct RelativeRow<Icon: View>: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  /// In the inspector, rather than in place of the open thread.
  let opensBeside: Bool
  @ViewBuilder let icon: Icon

  var body: some View {
    Button {
      if opensBeside { model.show(.thread(thread.id, title: thread.title)) } else { model.destination = .thread(thread.ref) }
    } label: {
      HStack(spacing: 8) {
        Label { Text(thread.title).lineLimit(1) } icon: { icon }
        Spacer(minLength: 4)
        RelativeState(thread: thread).font(.callout).fixedSize()
      }
      .contentShape(.rect)
    }
    .help(thread.title)
    .contextMenu {
      Button("Open in Main Area") { model.destination = .thread(thread.ref) }
      Button("Open in Inspector") { model.show(.thread(thread.id, title: thread.title)) }
      if model.canStop(thread) {
        Divider()
        Button("Stop", systemImage: "stop.fill") { model.stop(thread) }
      }
    }
  }
}

/// How another thread is doing, in a word.
struct RelativeState: View {
  let thread: ThreadSummary

  var body: some View {
    switch thread.status {
    case .working:
      HStack(spacing: 6) {
        if let since = thread.workingSince {
          Text(.currentDate, format: .reference(to: since, allowedFields: [.hour, .minute, .second], maxFieldCount: 1))
            .foregroundStyle(.secondary).monospacedDigit().accessibilityHidden(true)
        }
        ProgressView().controlSize(.mini).accessibilityLabel("Working")
      }
    case .waiting: Text("Waiting").foregroundStyle(.secondary)
    case .approval, .question: Text("Needs You").foregroundStyle(.orange)
    case .failed, .limited: Text("Stopped").foregroundStyle(.red)
    default: Text(ThreadRow.age(from: thread.lastMessageAt, to: .now)).foregroundStyle(.secondary)
    }
  }
}
