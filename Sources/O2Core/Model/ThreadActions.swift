import AppKit
import T3Kit

/// Offers to take back what just happened to one or more threads.
package struct UndoNotice {
  /// "Settle", as in "Undo Settle".
  package let name: String
  /// "Settled 2".
  package var summary: String { undone.count == 1 ? past : "\(past) \(undone.count)" }
  /// ⌘Z means this notice, until the person types something.
  package var ownsShortcut = true
  fileprivate let past: String
  fileprivate var undone: [(ref: Ref, commands: [Command])]
  fileprivate let id = UUID()
}

/// Something to do to threads that a person is asked about first.
package struct ThreadQuestion {
  package enum Kind { case unpin, archive, delete }
  package let kind: Kind
  package let refs: [Ref]
}

/// What a person does to threads from the sidebar, the menus and the palette. All of it works on
/// several threads at once.
extension AppModel {
  /// The picked threads, or the open one.
  package var chosen: [Ref] { picked.isEmpty ? selectedThread.map { [$0.ref] } ?? [] : visibleOrder.map(\.ref).filter(picked.contains) }
  package var chosenThreads: [ThreadSummary] { threads(chosen) }

  package func threads(_ refs: [Ref]) -> [ThreadSummary] { refs.compactMap { server($0.server)?.shell.threads[$0.id] } }

  package func togglePin(_ refs: [Ref]) {
    let threads = threads(refs)
    let unpinned = threads.filter { $0.pinnedAt == nil }
    if unpinned.isEmpty {
      ask(.unpin, refs, when: Choices.shared.asksBeforeUnpinning)
    } else {
      change(unpinned) { .pin(threadId: $0.id) }
    }
  }

  package func toggleSettled(_ refs: [Ref]) {
    let open = threads(refs).filter { !$0.isSettled }
    if open.isEmpty { change(threads(refs)) { .unsettle(threadId: $0.id) } } else { settle(open.map(\.ref)) }
  }

  package func settle(_ refs: [Ref]) {
    leave(refs)
    change(threads(refs), name: "Settle", past: "Settled", undo: { $0.undo(settling: true) }) { .settle(threadId: $0.id) }
  }

  package func snooze(_ refs: [Ref], until date: Date) {
    leave(refs)
    change(threads(refs), name: "Snooze", past: "Snoozed", undo: { $0.undo(snoozing: true) }) { .snooze(threadId: $0.id, until: date) }
  }

  package func wake(_ refs: [Ref]) { change(threads(refs)) { .unsnooze(threadId: $0.id) } }

  package func archive(_ refs: [Ref]) { ask(.archive, refs, when: Choices.shared.asksBeforeArchiving) }
  package func delete(_ refs: [Ref]) { ask(.delete, refs, when: Choices.shared.asksBeforeDeleting) }

  private func ask(_ kind: ThreadQuestion.Kind, _ refs: [Ref], when asks: Bool) {
    let question = ThreadQuestion(kind: kind, refs: refs)
    if asks { asking = question } else { confirmed(question) }
  }

  package func confirmed(_ question: ThreadQuestion) {
    let threads = threads(question.refs)
    if question.kind != .unpin { leave(question.refs) }
    switch question.kind {
    case .unpin: change(threads, name: "Unpin", past: "Unpinned", undo: { $0.undo(unpinning: true) }) { .unpin(threadId: $0.id) }
    case .archive: change(threads, name: "Archive", past: "Archived", undo: { [.unarchive(threadId: $0.id)] }) { .archive(threadId: $0.id) }
    case .delete: change(threads) { .delete(threadId: $0.id) }
    }
  }

  package func markUnread(_ refs: [Ref]) { change(threads(refs).filter(\.canBeUnread)) { .markUnread(threadId: $0.id) } }
  package func regenerateTitle(_ refs: [Ref]) { change(threads(refs)) { .regenerateTitle(threadId: $0.id) } }

  package func rename(_ ref: Ref, to title: String) {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let thread = threads([ref]).first, !title.isEmpty, title != thread.title else { return }
    change([thread]) { .rename(threadId: $0.id, title) }
  }

  package func link(to thread: ThreadSummary) -> ThreadLink? {
    server(thread.serverId)?.environmentId.map { ThreadLink(environmentId: $0, threadId: thread.id) }
  }

  package func copyLink(_ refs: [Ref]) {
    copy(threads(refs).compactMap { thread in link(to: thread)?.markdown(title: thread.title) }.joined(separator: "\n"))
  }

  package func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  /// Opens the thread at a place in the sidebar, counted from 1.
  package func jump(to number: Int) { if let thread = visibleOrder[safe: number - 1] { destination = .thread(thread.ref) } }

  package func undo() {
    guard let notice = undoNotice else { return }
    undoNotice = nil
    for (ref, commands) in notice.undone {
      Task {
        // Each step needs the one before it.
        for command in commands { guard await perform(command, on: server(ref.server)) else { return } }
      }
    }
  }

  /// The open thread is about to leave the list, so the next one that needs no waiting takes its place.
  private func leave(_ refs: [Ref]) {
    guard let open = selectedThread?.ref, refs.contains(open) else { return }
    let order = visibleOrder
    let index = order.firstIndex { $0.ref == open }
    let next = index.flatMap { index in
      (order[(index + 1)...] + order[..<index]).first { !refs.contains($0.ref) && ![.settled, .snoozed].contains($0.shelf(at: .now)) }
    }
    if let next { destination = .thread(next.ref) } else { newThread() }
  }

  private func change(
    _ threads: [ThreadSummary], name: String = "", past: String = "", undo: ((ThreadSummary) -> [Command])? = nil,
    _ command: @escaping (ThreadSummary) -> Command
  ) {
    picked = []
    // How to go back is worked out before anything changes.
    let steps = threads.map { ($0.ref, undo?($0) ?? []) }
    for (thread, step) in zip(threads, steps) {
      Task {
        let isDone = await perform(command(thread), on: server(thread.serverId))
        if isDone, undo != nil { offerUndo(name, past, step) }
      }
    }
  }

  private func offerUndo(_ name: String, _ past: String, _ step: (Ref, [Command])) {
    var notice = undoNotice?.name == name ? undoNotice! : UndoNotice(name: name, past: past, undone: [])
    notice = UndoNotice(name: name, past: past, undone: notice.undone.filter { $0.ref != step.0 } + [step])
    undoNotice = notice
    Task {
      try? await Task.sleep(for: .seconds(5))
      if undoNotice?.id == notice.id { undoNotice = nil }
    }
  }
}
