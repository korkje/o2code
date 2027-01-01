import O2Core
import SwiftUI
import T3Kit

/// Another conversation beside the open one: a side chat, or a subagent at work.
struct SideThreadView: View {
  @Environment(AppModel.self) private var model
  @State private var thread: ThreadModel
  /// In a window of its own rather than beside another thread.
  private let isAlone: Bool

  init(ref: Ref, isAlone: Bool = false) {
    _thread = State(initialValue: ThreadModel(id: ref))
    self.isAlone = isAlone
  }

  private var server: Server? { model.server(thread.id.server) }
  private var summary: ThreadSummary? { server?.shell.threads[thread.id.id] }

  var body: some View {
    TranscriptView(thread: thread, insets: EdgeInsets(), reserve: 0)
      .overlay {
        if let error = thread.error {
          ContentUnavailableView("Couldn’t Open This Thread", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if !thread.detail.isLoaded {
          ProgressView().controlSize(.small)
        } else if thread.blocks.isEmpty, summary?.isSideChat == true {
          ContentUnavailableView("Side Chat", systemImage: "bubble.left.and.bubble.right", description: Text("Ask about this thread without adding to it."))
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
      .background(Color(nsColor: .textBackgroundColor))
      .safeAreaInset(edge: .top, spacing: 0) { if !isAlone { header } }
      .task(id: server?.connection.map(ObjectIdentifier.init)) { if let connection = server?.connection { thread.attach(connection) } }
      .onDisappear { thread.detach() }
  }

  private var header: some View {
    HStack(spacing: 12) {
      if let summary { if summary.isSideChat { sideChat(summary) } else { subagent(summary) } } else { Spacer() }
      Button("Open in Main Area", systemImage: "arrow.up.forward.app") { model.destination = .thread(thread.id) }
        .labelStyle(.iconOnly).help("Open in the main area")
    }
    .font(.callout).foregroundStyle(.secondary).buttonStyle(.borderless)
    .padding(.horizontal, 16).padding(.vertical, 6)
  }

  @ViewBuilder private func sideChat(_ summary: ThreadSummary) -> some View {
    let isEmpty = thread.blocks.isEmpty
    Button("Add to Chat", systemImage: "text.badge.plus") {
      if let environment = server?.environmentId { model.attach(.thread(summary.id, title: summary.title, environment: environment)) }
    }
    .disabled(isEmpty).help(isEmpty ? "Available after the first message" : "Adds this side chat to the main thread’s next message")
    Spacer()
    Button("Delete Side Chat", systemImage: "trash") { model.delete([summary.ref]) }.labelStyle(.iconOnly).help("Delete the side chat")
  }

  @ViewBuilder private func subagent(_ summary: ThreadSummary) -> some View {
    if ![.working, .approval, .question, .waiting, .failed, .limited].contains(summary.status) { Text("Done") }
    RelativeState(thread: summary)
    Spacer()
    if model.canStop(summary) {
      Button("Stop Subagent", systemImage: "stop.fill") { model.stop(summary) }.labelStyle(.iconOnly).help("Stop the subagent")
    }
  }

  private var bottom: some View {
    VStack(spacing: 10) {
      ForEach(thread.pending.prefix(1)) { request in
        RequestCard(thread: thread.id, request: request, waiting: thread.pending.count - 1).id(request.id)
      }
      if summary?.isSideChat == true || (isAlone && summary?.isChild == false) {
        SideReply(thread: thread, isAlone: isAlone)
      }
    }
    .padding(12)
  }
}

/// A small message field: the full message box writes to the open thread.
private struct SideReply: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadModel
  let isAlone: Bool
  private var prompt: String { isAlone ? "Reply" : "Ask on the side" }
  @State private var isSending = false
  @State private var keyFound: String?
  @FocusState private var isFocused: Bool

  var body: some View {
    @Bindable var model = model
    let draft = model.sideDraft(thread.id)
    VStack(alignment: .leading, spacing: 6) {
      ForEach(draft.contexts) { context in
        HStack(spacing: 6) {
          Label(context.label, systemImage: "text.quote").lineLimit(1).foregroundStyle(.secondary)
          Button("Remove", systemImage: "xmark") { model.setSideDraft(thread.id) { $0.contexts.removeAll { $0.id == context.id } } }
            .labelStyle(.iconOnly).imageScale(.small).buttonStyle(.borderless)
        }
        .font(.callout)
      }
      HStack(alignment: .bottom, spacing: 8) {
        TextField(prompt, text: .init(get: { draft.text }, set: { text in model.setSideDraft(thread.id) { $0.text = text } }), axis: .vertical)
          .textFieldStyle(.plain).lineLimit(1...8).focused($isFocused).onSubmit(send)
        if let run = thread.detail.activeRun, draft.isEmpty {
          Button("Stop", systemImage: "stop.fill") { model.run(.stop(threadId: thread.id.id), on: model.server(thread.id.server)) }.id(run.id)
        } else {
          Button("Send", systemImage: "arrow.up", action: send).disabled(draft.isEmpty || isSending)
        }
      }
      .labelStyle(.iconOnly).buttonStyle(.borderless)
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .glassEffect(.regular, in: .rect(cornerRadius: 18))
    .task {
      guard isAlone || model.askedFor == Panel(.thread, thread.id.id).id else { return }
      model.askedFor = nil
      // The panel may still be sliding in, and a field takes the keyboard only once it is in the window.
      try? await Task.sleep(for: .milliseconds(100))
      isFocused = true
    }
    // This field can't keep a key out of the chat, so it asks. The message box can.
    .alert("Send a Key in the Chat?", isPresented: .init(get: { keyFound != nil }, set: { if !$0 { keyFound = nil } }), presenting: keyFound) { _ in
      Button("Send Anyway", role: .destructive) { send(evenKeys: true) }
      Button("Cancel", role: .cancel) {}
    } message: { name in
      Text("The message holds what looks like a key (\(name)). The agent will see it, and it stays in the conversation.")
    }
  }

  private func send() { send(evenKeys: false) }

  private func send(evenKeys: Bool) {
    guard !isSending else { return }
    if !evenKeys, let found = Secrets.detectAll(model.sideDraft(thread.id).text)?.secrets.first {
      keyFound = found.name
      return
    }
    isSending = true
    Task {
      await model.sendSide(thread.id)
      isSending = false
    }
  }
}

/// The subagents of the open thread, newest first.
struct SubagentsView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    let subagents = model.selectedThread.map { model.children(of: $0.ref, areSideChats: false) } ?? []
    if subagents.isEmpty {
      ContentUnavailableView("No Subagents", systemImage: "person.2", description: Text("Agents that this thread starts show up here."))
    } else {
      VStack(spacing: 0) { ScrollView {
        LazyVStack(alignment: .leading, spacing: 2) { ForEach(subagents) { agent in
            let found = model.server(agent.serverId)?.agent(agent.model?.agentId)
            RelativeRow(thread: agent, opensBeside: true) { AgentMark(driver: found?.driver ?? agent.model?.agentId ?? "", name: found?.name ?? "") }
          } }.padding(8)
      }
      .buttonStyle(CardButtonStyle()).labelStyle(CardLabelStyle())
      Divider()
      Text(Self.count(subagents)).font(.callout).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8) }
    }
  }

  /// "2 running, 1 needs you, 5 done".
  static func count(_ agents: [ThreadSummary]) -> String {
    let (running, asking) = (agents.count { [.working, .waiting].contains($0.status) }, agents.count { [.approval, .question].contains($0.status) })
    let failed = agents.count { [.failed, .limited].contains($0.status) }
    let done = agents.count - running - asking - failed
    return [(running, "running"), (asking, asking == 1 ? "needs you" : "need you"), (failed, "stopped"), (done, "done")]
      .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
  }
}

struct SidePanel: View {
  @Environment(AppModel.self) private var model
  let threadId: String

  /// Beside a page, the thread can be on any machine.
  private var server: Server? {
    model.server.flatMap { $0.shell.threads[threadId] == nil ? nil : $0 } ?? model.servers.first { $0.shell.threads[threadId] != nil } ?? model.server
  }

  var body: some View { if let server { SideThreadView(ref: Ref(server: server.id, id: threadId)) } }
}
