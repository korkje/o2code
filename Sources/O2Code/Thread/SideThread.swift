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
    HStack {
      if thread.detail.activeRun != nil {
        ProgressView().controlSize(.mini)
        Text("Working")
      }
      Spacer()
      Button("Open in Main Area", systemImage: "arrow.up.left.and.arrow.down.right") { model.destination = .thread(thread.id) }
        .labelStyle(.iconOnly).help("Open in the main area")
    }
    .font(.callout).foregroundStyle(.secondary).buttonStyle(.borderless)
    .padding(.horizontal, 16).padding(.vertical, 6)
  }

  private var bottom: some View {
    VStack(spacing: 10) {
      ForEach(thread.pending.prefix(1)) { request in
        RequestCard(threadId: thread.id.id, request: request, waiting: thread.pending.count - 1).id(request.id)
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
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2) { ForEach(subagents) { ChildRow(thread: $0) } }.padding(8)
      }
      .buttonStyle(CardButtonStyle())
    }
  }
}

private struct ChildRow: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  var body: some View {
    Button { model.show(.thread(thread.id, title: thread.title)) } label: {
      HStack(spacing: 8) {
        Text(thread.title).lineLimit(1)
        Spacer(minLength: 4)
        switch thread.status {
        case .working: ProgressView().controlSize(.mini).accessibilityLabel("Working")
        case .approval, .question, .waiting: Text("Needs You").foregroundStyle(.orange)
        case .failed, .limited: Text("Stopped").foregroundStyle(.red)
        default: Text(thread.lastMessageAt, format: .relative(presentation: .numeric)).foregroundStyle(.tertiary)
        }
      }
      .contentShape(.rect)
    }
  }
}

/// Rows of the details card: the subagents, the side chats, and a way to start one.
struct ChildrenRows: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  var body: some View {
    let subagents = model.children(of: thread.ref, areSideChats: false)
    let working = subagents.count { $0.status == .working }
    if !subagents.isEmpty {
      Button { model.show(Panel(.subagents)) } label: {
        HStack {
          Label("Subagents", systemImage: "person.2")
          Spacer(minLength: 4)
          Text(working > 0 ? "\(working) working" : "\(subagents.count)").foregroundStyle(.secondary)
        }
        .contentShape(.rect)
      }
    }
    if !thread.isChild {
      ForEach(model.children(of: thread.ref, areSideChats: true).prefix(3)) { chat in
        Button { model.show(.thread(chat.id, title: chat.title)) } label: {
          Label(chat.title, systemImage: "bubble.left.and.bubble.right").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
      }
      Button { model.startSideChat() } label: {
        Label("New Side Chat", systemImage: "plus.bubble").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
      }
    }
  }
}

struct SidePanel: View {
  @Environment(AppModel.self) private var model
  let threadId: String

  var body: some View { if let server = model.server { SideThreadView(ref: Ref(server: server.id, id: threadId)) } }
}
