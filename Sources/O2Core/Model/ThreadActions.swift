import AppKit
import T3Kit

/// Offers to take back what just happened to one or more threads.
package struct UndoNotice {
  /// "Settle", as in "Undo Settle".
  package let name: String
  /// "Settled 2".
  package var summary: String { undone.count > 1 ? "\(past) \(undone.count)" : past }
  /// ⌘Z means this notice, until the person types something.
  package var ownsShortcut = true
  fileprivate let past: String
  fileprivate var undone: [(ref: Ref, commands: [Command])]
  /// For what never reached a server.
  fileprivate var putBack: (() -> Void)?
  fileprivate let id = UUID()
}

/// Something to do to threads that a person is asked about first.
package struct ThreadQuestion {
  package enum Kind { case unpin, archive, delete }
  package let kind: Kind
  package let refs: [Ref]
  /// The folder that nobody else would use once this thread is gone.
  package var worktree: String?
}

/// A new group for these threads that is getting a name.
package struct GroupNaming {
  package let refs: [Ref]
  package init(refs: [Ref]) { self.refs = refs }
}

/// A thread on its way to another project of its machine.
package struct Relocation: Identifiable {
  package enum Target: Hashable { case project(String), scratch }
  package let thread: Ref
  package var target: Target?
  package var id: Ref { thread }
  package init(_ thread: Ref, to target: Target? = nil) { (self.thread, self.target) = (thread, target) }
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
    guard kind == .delete, let (thread, worktree) = ownWorktree(refs) else {
      if asks { asking = question } else { confirmed(question) }
      return
    }
    Task {
      let isAlone = await isAlone(thread, in: worktree)
      if isAlone { asking = ThreadQuestion(kind: kind, refs: refs, worktree: worktree) } else if asks { asking = question } else { confirmed(question) }
    }
  }

  /// The worktree of a single thread that could go with it. T3 can be set to clean up by itself, and
  /// then there is nothing to ask.
  private func ownWorktree(_ refs: [Ref]) -> (ThreadSummary, String)? {
    guard refs.count == 1, let thread = threads(refs).first, let worktree = thread.worktree, let server = server(thread.serverId), server.status == .online,
      project(thread.projectRef)?.isScratch == false, !server.startDefaults(projectId: thread.projectId).removesWorktrees,
      !server.shell.projects.contains(where: { $0.path == worktree })
    else { return nil }
    return (thread, worktree)
  }

  /// Only the server knows every thread in a folder, archived ones too. Without its word the folder stays.
  private func isAlone(_ thread: ThreadSummary, in worktree: String) async -> Bool {
    guard let server = server(thread.serverId),
      let answer = try? await server.connection?.call("orchestration.getWorktreeThreadIds", ["worktreePath": .string(worktree)], limit: .seconds(5)),
      let others = answer["threadIds"]?.array?.compactMap(\.string)
    else { return false }
    // Its subagents and side chats go with it.
    var gone: Set = [thread.id]
    while let more = server.shell.threads.values.first(where: { $0.isChild && !gone.contains($0.id) && $0.parentId.map(gone.contains) == true }) { gone.insert(more.id) }
    return gone.isSuperset(of: others)
  }

  package func confirmed(_ question: ThreadQuestion, removingWorktree: Bool = false) {
    let threads = threads(question.refs)
    if removingWorktree, let worktree = question.worktree, let thread = threads.first { return deleteWithWorktree(thread, worktree) }
    if question.kind != .unpin { leave(question.refs) }
    switch question.kind {
    case .unpin: change(threads, name: "Unpin", past: "Unpinned", undo: { $0.undo(unpinning: true) }) { .unpin(threadId: $0.id) }
    case .archive: change(threads, name: "Archive", past: "Archived", undo: { [.unarchive(threadId: $0.id)] }) { .archive(threadId: $0.id) }
    case .delete: change(threads) { .delete(threadId: $0.id) }
    }
  }

  private func deleteWithWorktree(_ thread: ThreadSummary, _ worktree: String) {
    guard let server = server(thread.serverId), let root = project(thread.projectRef)?.path else { return }
    leave([thread.ref])
    Task {
      guard await perform(.delete(threadId: thread.id), on: server) else { return }
      do { _ = try await server.connection?.call("vcs.removeWorktree", ["cwd": .string(root), "path": .string(worktree), "force": true]) } catch {
        problem = "The thread is deleted, but its worktree is still there. \(error.localizedDescription)"
      }
    }
  }

  // MARK: A project of its own

  /// A thread that began without a project can become one, with the folder it works in.
  package func canBecomeProject(_ ref: Ref) -> Bool {
    guard let thread = thread(ref), let server = server(ref.server) else { return false }
    return thread.worktree != nil && !thread.isSideChat && server.capabilities["threadProjectFromScratch"]?.bool == true && project(thread.projectRef)?.isScratch == true
  }

  package func becomeProject(_ ref: Ref) {
    guard let connection = server(ref.server)?.connection else { return }
    Task { do { _ = try await connection.call("projects.createFromThread", ["threadId": .string(ref.id)]) } catch { problem = error.localizedDescription } }
  }

  package func markUnread(_ refs: [Ref]) { change(threads(refs).filter(\.canBeUnread)) { .markUnread(threadId: $0.id) } }
  package func regenerateTitle(_ refs: [Ref]) { change(threads(refs)) { .regenerateTitle(threadId: $0.id) } }

  package func rename(_ ref: Ref, to title: String) {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let thread = threads([ref]).first, !title.isEmpty, title != thread.title else { return }
    change([thread]) { .rename(threadId: $0.id, title) }
  }

  // MARK: Groups

  /// Those a thread can join, on any machine.
  package var openGroups: [ThreadGroup] { ThreadGroup.open(in: servers.filter(\.hasGroups).flatMap(\.shell.listed)) }

  package func canGroup(_ refs: [Ref]) -> Bool { !refs.isEmpty && refs.allSatisfy { server($0.server)?.hasGroups == true } }

  package func setGroup(_ refs: [Ref], to group: ThreadGroup?) {
    guard canGroup(refs) else { return }
    change(threads(refs).filter { $0.group?.id != group?.id }) { .setGroup(threadId: $0.id, group, from: $0.group) }
  }

  /// A name that is taken means the group that has it.
  package func named(_ naming: GroupNaming, _ name: String) {
    guard let group = ThreadGroup(named: name) else { return }
    let existing = openGroups.first { $0.name.localizedCaseInsensitiveCompare(group.name) == .orderedSame }
    setGroup(naming.refs, to: existing ?? group)
  }

  package func edit(_ group: ThreadGroup, name: String, icon: ProjectIcon?) {
    guard let next = group.edited(name: name, icon: icon), next != group else { return }
    change(members(of: group)) { .setGroup(threadId: $0.id, next, from: $0.group) }
  }

  /// Where a new thread of the group can start: the projects its threads are in.
  package func projects(of group: ThreadGroup) -> [Project] {
    var seen: Set<Ref> = []
    return members(of: group).filter { seen.insert($0.projectRef).inserted }.compactMap { project($0.projectRef) }
      .filter { !$0.isArchived && server($0.serverId)?.status == .online }
  }

  // MARK: Another project

  package func canRelocate(_ ref: Ref) -> Bool {
    guard let thread = thread(ref), let server = server(ref.server) else { return false }
    return server.status == .online && server.capabilities["threadWorkspaceMoves"]?.bool == true && !thread.isChild
      && (thread.departure == nil || thread.departure?.state == .failed)
  }

  /// A thread in a worktree can also go back to its own project's folder.
  package func projectsToMove(_ ref: Ref) -> [Project] {
    guard let thread = thread(ref) else { return [] }
    return projects.filter { $0.serverId == ref.server && !$0.isScratch && ($0.id != thread.projectId || thread.worktree != nil) }
  }

  /// Says why when it does not work.
  package func relocate(_ ref: Ref, to target: Relocation.Target) async -> String? {
    guard let connection = server(ref.server)?.connection else { return "Not connected right now." }
    let place: JSON = switch target {
    case .project(let id): ["type": "project", "projectId": .string(id)]
    case .scratch: ["type": "scratch"]
    }
    do {
      _ = try await connection.call("threads.moveWorkspace", ["threadId": .string(ref.id), "target": place])
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  package func ungroup(_ group: ThreadGroup) { setGroup(members(of: group).map(\.ref), to: nil) }

  /// Also those that a filter hides.
  private func members(of group: ThreadGroup) -> [ThreadSummary] {
    servers.filter(\.hasGroups).flatMap(\.shell.listed).filter { $0.group?.id == group.id && !$0.isArchived }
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
  package func jump(to number: Int) { if let place = visiblePlaces[safe: number - 1] { destination = place } }

  package func undo() {
    guard let notice = undoNotice else { return }
    undoNotice = nil
    notice.putBack?()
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
    show(notice)
  }

  /// `over` runs once there is no way back any more.
  func offerUndo(_ name: String, _ past: String, putBack: @escaping () -> Void, over: @escaping () -> Void) {
    var isBack = false
    let notice = UndoNotice(name: name, past: past, undone: [], putBack: { isBack = true; putBack() })
    show(notice)
    Task {
      try? await Task.sleep(for: .seconds(6))
      if !isBack { over() }
    }
  }

  private func show(_ notice: UndoNotice) {
    undoNotice = notice
    Task {
      try? await Task.sleep(for: .seconds(5))
      if undoNotice?.id == notice.id { undoNotice = nil }
    }
  }
}
