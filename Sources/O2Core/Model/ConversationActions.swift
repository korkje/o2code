import AppKit
import T3Kit

/// What a person does with the messages of a thread.
extension AppModel {
  /// A thread of its own with everything up to and including a turn.
  package func fork(_ thread: ThreadModel, after runId: String) {
    let title = threads([thread.id]).first.map { "\($0.title) fork" }
    Task {
      if let ref = await fork(thread.id, after: runId, title: title, isSideChat: false) { destination = .thread(ref) }
    }
  }

  /// A side question about the thread, beside it.
  package func startSideChat(quoting quote: Quote? = nil) {
    guard let thread = selectedThread, !thread.isChild else { return }
    Task {
      guard let ref = await fork(thread.ref, after: nil, title: "Side chat", isSideChat: true) else { return }
      if let quote { setSideDraft(ref) { $0.contexts.append(DraftContext(quote)) } }
      guard selectedThread?.ref == thread.ref else { return }
      if Choices.shared.sideChatsOpenBeside { show(.thread(ref.id, title: "Side Chat")) } else { destination = .thread(ref) }
    }
  }

  private func fork(_ source: Ref, after runId: String?, title: String?, isSideChat: Bool) async -> Ref? {
    let target = Ref(server: source.server, id: UUID().uuidString.lowercased())
    guard await perform(.fork(threadId: source.id, runId: runId, into: target.id, title: title, isSideChat: isSideChat), on: server(source.server)) else { return nil }
    // It reaches the list apart from the answer.
    for _ in 0..<100 where server(target.server)?.shell.threads[target.id] == nil { try? await Task.sleep(for: .milliseconds(50)) }
    return target
  }

  /// Goes back to just before a message and puts it in the message box, to be written again.
  package func rewind(_ thread: ThreadModel, to entry: Entry, restoringFiles: Bool) {
    guard case .user(let text, _) = entry.content, let checkpoint = thread.detail.checkpoint(before: entry) else { return }
    Task {
      guard await perform(.rewind(threadId: thread.id.id, checkpoint, restoringFiles: restoringFiles), on: server(thread.id.server)) else { return }
      // The server only says it will try. The turn leaves the thread once the agent has gone back too.
      for _ in 0..<150 {
        if thread.detail.hasLeft(entry) {
          // Something written in the meantime stays.
          setSideDraft(thread.id) { if $0.text.isEmpty { $0.text = text } }
          return
        }
        try? await Task.sleep(for: .milliseconds(200))
      }
      problem = "The thread could not go back. Its agent may not be able to, or it is still trying."
    }
  }

  /// The server only puts files back in a thread's own worktree, where nobody else works.
  package func canRestoreFiles(_ thread: ThreadModel, to entry: Entry) -> Bool {
    server(thread.id.server)?.shell.threads[thread.id.id]?.worktree != nil && thread.detail.checkpoint(before: entry)?.restoresFiles == true
  }

  package func implement(_ plan: Entry, in thread: ThreadModel) {
    guard case .plan(let text) = plan.content, let planId = plan.planId else { return }
    let server = server(thread.id.server)
    Task {
      guard await perform(.setPlanning(threadId: thread.id.id, false), on: server) else { return }
      await perform(.implement(threadId: thread.id.id, planId: planId, plan: text), on: server)
    }
  }

  /// Starts a new thread with the plan as its message, to look over and send.
  package func implementElsewhere(_ plan: Entry, from thread: ThreadModel) {
    guard case .plan(let text) = plan.content, let project = threads([thread.id]).first?.projectRef else { return }
    destination = .newThread(project)
    draft = Command.implementing(text)
  }

  /// Threads that belong to one thread: its subagents or its side chats, newest first.
  /// Threads made from this one that stand on their own.
  package func forks(of thread: ThreadSummary) -> [ThreadSummary] {
    guard let threads = server(thread.serverId)?.shell.threads.values else { return [] }
    return threads.filter { $0.forkedFromId == thread.id && !$0.isArchived }.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
  }

  package func children(of ref: Ref, areSideChats: Bool) -> [ThreadSummary] {
    guard let threads = server(ref.server)?.shell.threads.values else { return [] }
    return threads.filter { $0.isChild && !$0.isArchived && $0.parentId == ref.id && $0.isSideChat == areSideChats }.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
  }
}

extension DraftContext {
  /// A quote has no record at the server; its link goes into the message where the chip stands.
  package init(_ quote: Quote) { self.init(kind: "quote", label: quote.label, fields: ["link": .string(quote.markdown)]) }

  /// A reply to one answer, which is named by how it begins.
  package init(replyTo opening: Quote, entryId: String) {
    self.init(
      id: Self.contextId("response_" + opening.messageId), kind: "response", label: Self.label(String(opening.text.prefix(64)), fallback: "response"),
      fields: ["citation": opening.citation, "itemId": .string(entryId)])
  }
}
