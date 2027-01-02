import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The whole thread as one native text view, so selection, copy, find and Look Up work across it.
struct TranscriptView: NSViewRepresentable {
  @Environment(AppModel.self) private var model
  let thread: ThreadModel
  let insets: EdgeInsets
  let reserve: Double
  /// The width it is on its way to, while a panel beside it moves.
  var ahead: Double?
  var find: ThreadFind?
  var map: ThreadMap?

  /// The threads read last keep their text, so going back to one is a matter of putting it in place.
  func makeCoordinator() -> Coordinator {
    // Only the main area passes a map. A thread beside it has a view of its own.
    guard map != nil else { return Coordinator(thread: thread, model: model, find: find, map: map) }
    let tools = ThreadTools.of(thread)
    if let kept = tools.text, kept.scroll.superview == nil {
      kept.connect(find: find, map: map)
      return kept
    }
    let made = Coordinator(thread: thread, model: model, find: find, map: map)
    tools.text = made
    return made
  }

  static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) { coordinator.left() }

  func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }

  func updateNSView(_ view: NSScrollView, context: Context) {
    let choices = Choices.shared
    // What an agent said while it worked can be found too.
    let toolCalls = find?.isShown == true && choices.toolCalls == .answersOnly ? .none : choices.toolCalls
    context.coordinator.update(
      blocks: Transcript.blocks(thread.blocks, showing: toolCalls, isRunning: thread.detail.activeRun != nil), size: choices.textSize, width: Column.text, outputs: thread.outputs, pictures: thread.pictures, hasOlder: thread.detail.olderCursor != nil, insets: insets,
      reserve: reserve, ahead: ahead)
    context.coordinator.follow(spoken: Extensions.app.spoken?())
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    let scroll = NSScrollView()
    private let text: TranscriptTextView
    private let thread: ThreadModel
    private let model: AppModel
    private var find: ThreadFind?
    private var map: ThreadMap?
    /// Where the messages a person wrote start in the text.
    private var starts: [Int] = []
    private var renderer = BlockRenderer()
    private var widest = 0.0
    /// Set until the thread has been brought to where a person wants to start reading.
    private var isOpening = true

    /// What is in the text. Pieces that are still to come in above are only in `all`.
    private var pieces: [Piece] = []
    private var all: [Piece] = []
    /// How many of `all`, from the top, are not in the text yet. They come in a few at a time,
    /// since laying out a long thread at once would hold up the window.
    private var waiting = 0
    private var filling: Task<Void, Never>?
    /// The views inside the text, by id. Nil for those no part wants to draw.
    private var items: [String: InlineItem?] = [:]
    private var lengths: [Int] = []
    private let activity = LiveActivity()
    private var opened: Set<String> = []
    private var wasSearching = false
    /// A search also looks through what is folded.
    private func isOpen(_ id: String) -> Bool { opened.contains(id) || find?.isShown == true }
    private var outputs: [String: String] = [:]
    private var pictures: [String: NSImage] = [:]
    private var blocks: [Block] = []
    private var hasOlder = false
    private var reserve = 0.0
    private var followsEnd = true

    init(thread: ThreadModel, model: AppModel, find: ThreadFind?, map: ThreadMap?) {
      self.thread = thread
      self.model = model
      text = TranscriptTextView.make()
      super.init()
      text.delegate = self
      text.quote = { [weak self] in self?.quote($0) }
      text.act = { [weak self] quote, aside in
        guard let self else { return }
        if aside { self.model.startSideChat(quoting: quote) } else { self.model.attach(DraftContext(quote)) }
      }
      text.canAskAside = { [weak self] in self?.model.selectedThread?.isChild == false && self?.model.selectedThread?.ref == self?.thread.id }
      text.canRead = { Extensions.app.readAloud != nil }
      text.read = { [weak self] in self?.read(from: $0) }
      text.itemsForLink = { [weak self] url in
        guard let self, !["o2", "http", "https", "mailto"].contains(url.scheme?.lowercased() ?? ""), self.model.openThread === self.thread else { return [] }
        return Extensions.app.fileLinkMenu?(url, self.model) ?? []
      }
      text.owner = { [weak self] in self?.owner(of: $0) }
      scroll.documentView = Paper(text)
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.automaticallyAdjustsContentInsets = false
      scroll.contentView.postsBoundsChangedNotifications = true
      scroll.postsFrameChangedNotifications = true
      let center = NotificationCenter.default
      center.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll)
      center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
      connect(find: find, map: map)
    }

    /// Readies it for a view that shows the thread, the first or a later one.
    func connect(find: ThreadFind?, map: ThreadMap?) {
      (self.find, self.map) = (find, map)
      // Left part way up, a thread is found again as it was. Otherwise reading starts at the end.
      let place = map == nil ? nil : Self.places[thread.id]
      if let place { opened = place.opened }
      (leftAt, isOpening, followsEnd) = (place, true, place == nil)
      find?.text = text
      find?.reveal = { [weak self] in self?.reveal($0) }
      find?.loadAll = { [weak self] in
        self?.fillNow()
        while let self, self.find?.isShown == true, self.thread.detail.olderCursor != nil, self.thread.error == nil {
          let before = self.thread.detail.olderCursor
          await self.thread.loadOlder()
          if self.thread.detail.olderCursor == before { return }
        }
      }
      map?.go = { [weak self] in self?.show(message: $0) }
      map?.goToEnd = { [weak self] in
        self?.followsEnd = true
        self?.scrollToEnd()
      }
    }

    func update(blocks: [Block], size: Double, width: Double, outputs: [String: String], pictures: [String: NSImage], hasOlder: Bool, insets: EdgeInsets, reserve: Double, ahead: Double?) {
      let isSearching = find?.isShown == true
      defer { wasSearching = isSearching }
      let isSame = isSearching == wasSearching && size == renderer.size && width == widest && blocks == self.blocks && outputs == self.outputs && pictures == self.pictures && reserve == self.reserve
      if thread.awaitsOwnMessage, let last = Self.lastQuestion(blocks), last != Self.lastQuestion(self.blocks) {
        thread.awaitsOwnMessage = false
        followsEnd = true
      }
      // What a step put out came too late to open along with it.
      let opens = outputs != self.outputs && blocks == self.blocks && size == renderer.size && width == widest
      self.blocks = blocks
      renderer.size = size
      renderer.folder = folder
      if widest != 0, width != widest { column = 0 }
      widest = width
      self.outputs = outputs
      self.pictures = pictures
      self.hasOlder = hasOlder
      let next = NSEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
      let changesInsets = scroll.contentInsets.top != next.top || scroll.contentInsets.bottom != next.bottom
      if changesInsets { quietly { scroll.contentInsets = next } }
      self.reserve = reserve
      follow(ahead)
      if opens { moving { refresh() } } else if !isSame || all.isEmpty { refresh() } else if isOpening, available > 100 { quietly { openWhenReady() } }
      if changesInsets, followsEnd, gliding == nil { scrollToEnd() }
    }

    private static func lastQuestion(_ blocks: [Block]) -> String? { blocks.last { if case .user = $0 { true } else { false } }?.id }

    /// The person went elsewhere. A search does not wait for them.
    func left() {
      if let find { Task { find.reset() } }
      stopGliding()
      guard map != nil, !pieces.isEmpty else { return }
      Self.places[thread.id] = followsEnd ? nil : place
      if Self.places.count > 100, let any = Self.places.keys.first(where: { $0 != thread.id }) { Self.places[any] = nil }
    }

    /// Where a person was reading: a piece, and how far its top is from the top of the view.
    private struct Place {
      var piece: String
      var offset: Double
      var opened: Set<String>
    }
    private static var places: [Ref: Place] = [:]
    private var leftAt: Place?
    /// The top of what is on screen. The scroll view itself loses it when it leaves the window.
    private var readingTop = 0.0

    private var place: Place? {
      var (start, last) = (0, Place?.none)
      for (piece, length) in zip(pieces, lengths) {
        let offset = text.top(ofCharacter: start) - readingTop
        if offset > scroll.contentInsets.top, last != nil { break }
        last = Place(piece: piece.id, offset: offset, opened: opened)
        start += length
      }
      return last
    }

    /// Where the text is now, for following a move: the room, its left edge, its width, and what is at the top.
    var studioPlace: String {
      let first = text.firstVisibleCharacter
      return "wrapped in \(Int(wrapTime / .milliseconds(1))) ms of \(text.textStorage?.length ?? 0), room \(Int(scroll.frame.width)) text at \(Int(text.frame.minX)) wide \(Int(column)) reserve \(Int(reserve)) top \(first) \(Int(text.top(ofCharacter: first) - scroll.contentView.bounds.minY)) from end \(Int(end - scroll.contentView.bounds.minY))"
    }

    /// How often a change of size reached the text, for measuring.
    static var layouts = 0

    /// The width the text is wrapped to. It stays while a side panel moves: wrapping a long thread
    /// anew takes longer than a frame, and lines that keep changing are no pleasure to look at.
    private var column = 0.0
    private var seenWidth = 0.0
    private var settling: Task<Void, Never>?
    /// What wrapping everything took the last time.
    private var wrapTime = Duration.zero

    private var folder: String? {
      let summary = model.server(thread.id.server)?.shell.threads[thread.id.id]
      return summary.flatMap { $0.worktree ?? model.project($0.projectRef)?.path }
    }

    /// A panel beside the text moves. The text is wrapped for the end of that at once, and goes there with the panel.
    private struct Slide {
      let from: Double, to: Double
      let left: Double
    }
    private var slide: Slide?

    private func follow(_ ahead: Double?) {
      let to = ahead.map { $0 - (scroll.frame.width - scroll.contentSize.width) }
      guard to != slide?.to, column > 0, scroll.contentSize.width > 0 else { return }
      // Turning around goes back the way it came.
      let start = slide.map { ($0.to, goal) } ?? (scroll.contentSize.width, placedAt)
      slide = to.map { Slide(from: start.0, to: $0, left: start.1) }
      settling?.cancel()
      settling = nil
      if widthToWrapTo != column { wrap() } else { putText() }
    }

    private var available: Double { (slide?.to ?? scroll.contentSize.width) - reserve }
    private var placedAt = 0.0
    /// The left edge the text ends at, when it moves.
    private var goal = 0.0

    private func putText() {
      var left = max(Column.margin, (available - (slide == nil ? column : widthToWrapTo)) / 2)
      goal = left
      if let slide, slide.from != slide.to {
        left = slide.left + (left - slide.left) * min(1, max(0, (scroll.contentSize.width - slide.from) / (slide.to - slide.from)))
      }
      placedAt = left
      text.place(column: column, x: left)
    }

    /// The size the position was last fitted to. Until then, moves come from the change of size.
    private var fittedSize = NSSize.zero

    @objc private func resized() {
      // It has no size while it is out of the window, and gets the old one back.
      guard scroll.contentSize.width > 0 else { return }
      defer { fittedSize = scroll.frame.size }
      guard scroll.contentSize.width != seenWidth else {
        if followsEnd { scrollToEnd() }
        return
      }
      let isFirst = seenWidth == 0
      seenWidth = scroll.contentSize.width
      // Someone pulling at the window's edge sees the text follow, when that is quick enough.
      if isFirst || slide == nil && scroll.window?.inLiveResize == true && wrapTime < .milliseconds(6) { return wrap() }
      putText()
      guard slide == nil else {
        if followsEnd { scrollToEnd() }
        return
      }
      settling?.cancel()
      settling = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(140))
        guard let self, !Task.isCancelled else { return }
        settling = nil
        wrap()
      }
    }

    /// Fits the text to the width there is now. What the reader was at stays where it was.
    private func wrap() {
      Self.layouts += 1
      let next = widthToWrapTo
      if next > 100, next != column, text.textStorage?.length ?? 0 > 12_000 { return wrapBeside(next) }
      wrapping?.cancel()
      wrapping = nil
      let reading = followsEnd || text.textStorage?.length == 0 ? nil : text.firstVisibleCharacter
      let offset = reading.map { text.top(ofCharacter: $0) - scroll.contentView.bounds.minY }
      wrapTime = ContinuousClock().measure { refresh() }
      if followsEnd { scrollToEnd() } else if let reading, let offset { move(to: min(end, max(-scroll.contentInsets.top, text.top(ofCharacter: reading) - offset))) }
    }

    private var widthToWrapTo: Double { min(widest, available - 2 * Column.margin) }
    private var wrapping: Task<Void, Never>?

    /// Wraps a long text beside the one on screen, which stays as it is until then.
    private func wrapBeside(_ next: Double) {
      wrapTime = .milliseconds(100)
      wrapping?.cancel()
      wrapping = Task { [weak self] in
        guard let self else { return }
        let parts = all.map { part in
          var part = part
          if part.width != nil { part.width = next }
          return part
        }
        guard let (whole, drawn) = await typeset(parts, next), !Task.isCancelled else { return }
        wrapping = nil
        guard next == widthToWrapTo else { return wrap() }
        column = next
        quietly {
          put(whole, parts, drawn)
          putText()
        }
        refresh()
      }
    }

    // MARK: Content

    private func refresh() {
      guard available > 100 else { return }
      quietly { fill() }
    }

    private func fill() {
      if settling == nil && wrapping == nil || column == 0 { column = widthToWrapTo }
      putText()

      let isRunning = thread.detail.activeRun != nil
      var wanted: Set<String> = []
      func arrived(_ keys: [String]) -> [String: NSImage] {
        wanted.formUnion(keys)
        return Dictionary(keys.compactMap { key in pictures[key].map { (key, $0) } }, uniquingKeysWith: { $1 })
      }
      let lastAnswer = blocks.last { if case .answer = $0 { true } else { false } }?.id

      // What a turn changed stands under its answer.
      var changes: [Int: Piece.Changes] = [:]
      for case .changes(_, let files, let turn?) in blocks {
        changes[turn] = .init(turn: turn, files: files.count, added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed })
      }

      var steerBefore = -2
      var next = blocks.enumerated().flatMap { index, block -> [Piece] in
        if case .changes(_, _, _?) = block { return [] }
        if case .answer(let entry) = block {
          let chunks = MarkdownChunks.split(entry.content.text)
          return chunks.enumerated().map { index, text in
            let isLast = index == chunks.count - 1
            var piece = Piece(id: "\(entry.id)#\(index)", content: .answer(text, isLast: isLast))
            // While an answer still comes in, its last chunk may be half a diagram.
            if !isLast || !entry.isStreaming, let item = codeView(text, piece.id) { fill(&piece, with: item) }
            piece.pictures = arrived(Markdown.files(in: text))
            let isDone = entry.runId.flatMap { thread.detail.runs[$0] }.map { !$0.isActive } ?? true
            if isLast, isDone {
              piece.footer = .init(
                entryId: entry.id, date: entry.completedAt ?? entry.startedAt, forkRunId: entry.isLocal ? entry.runId : nil,
                isAlwaysShown: entry.id == lastAnswer && !isRunning, isAnswer: true,
                changes: entry.isShownMidway ? nil : entry.runId.flatMap { thread.detail.runs[$0] }.flatMap { changes[Int($0.ordinal)] })
              piece.footer?.status = ["completed", ""].contains(entry.status) ? nil : (entry.stateName ?? entry.status.capitalized)
              piece.footer?.canReply = map != nil && entry.messageId != nil && !entry.content.text.allSatisfy(\.isWhitespace)
              piece.footer?.isCopied = copied == entry.id
            }
            return piece
          }
        }
        if case .working(_, let since) = block {
          activity.since = since
          return [live(Piece(id: block.id, content: .block(block)), "working", "Working", height: 34) { [activity] in WorkingRow(activity: activity, item: $0) }]
        }
        if case .live(_, let entries) = block {
          let group = BlockRenderer.group(entries)
          let isOpen = !entries.isEmpty && opened.contains(group)
          activity.show(entries, isOpen: isOpen, folder: renderer.folder, size: renderer.size) { [weak self] in self?.toggle(group) }
          var row = live(Piece(id: block.id, content: .block(block)), "activity", "What the agent does now", height: 26) { [activity] in ActivityRow(activity: activity, item: $0) }
          var looked = Piece(id: "\(block.id)#pictures", content: .looked(entries))
          looked.pictures = arrived(entries.compactMap { entry in entry.work?.image.map { "file:\($0)" } })
          let pictures = looked.pictures.isEmpty ? [] : [looked]
          row.isFollowed = isOpen || !pictures.isEmpty
          guard isOpen else { return [row] + pictures }
          // Each step on its own, as the line above already tells what they come to.
          var steps = Piece(id: "\(block.id)#steps", content: .steps(entries))
          for entry in entries where opened.contains(entry.id) { steps.opened[entry.id] = outputs[entry.id] ?? "" }
          return [row, steps] + pictures
        }
        var piece = Piece(id: block.id, content: .block(block))
        switch block {
        case .user(let entry) where entry.movedFrom != nil:
          return [Piece(id: block.id, content: .divider(words(movedFrom: entry.movedFrom!)))]
        case .user(let entry):
          defer { steerBefore = [.steered, .unread].contains(entry.delivery) ? index : -2 }
          piece.width = column
          piece.author = entry.guest
          if entry.startsFresh { piece.above = .init(symbol: "sparkle", text: "New Session") }
          if opened.contains("files:\(entry.id)") { piece.opened["files:\(entry.id)"] = "" }
          piece.sender = sender(of: entry)
          if isOpen(entry.id) { piece.opened[entry.id] = "" }
          if !entry.isFolded || isOpen(entry.id) {
            piece.footer = .init(entryId: entry.id, date: entry.startedAt ?? entry.completedAt, canEdit: thread.detail.checkpoint(before: entry) != nil)
            piece.footer?.isCopied = copied == entry.id
            piece.footer?.notes = notes(on: entry, continuesSteer: steerBefore == index - 1)
          }
          if case .user(_, let attachments) = entry.content { piece.pictures = arrived(attachments.filter(\.isImage).map { "attachment:\($0.id)" }) }
        case .work(let stretch):
          if isOpen(stretch.id) { piece.opened[stretch.id] = "" }
          guard stretch.fold == nil || isOpen(stretch.id) else { break }
          for row in stretch.rows {
            switch row {
            case .steps(let entries):
              if case let group = BlockRenderer.group(entries), opened.contains(group) { piece.opened[group] = "" }
            case .agents(let entries):
              if case let id = "agents:\(entries[0].id)", opened.contains(id) { piece.opened[id] = "" }
            case .other: break
            }
          }
          for entry in stretch.entries where opened.contains(entry.id) { piece.opened[entry.id] = outputs[entry.id] ?? "" }
          piece.pictures = arrived(stretch.entries.compactMap { entry in entry.work?.image.map { "file:\($0)" } })
        case .visual(let entry):
          let id = "visual:\(entry.id)"
          if items[id] == nil { items[id] = .some(Extensions.app.visuals.lazy.compactMap { $0(entry, self.thread) }.first) }
          if let item = items[id] ?? nil { fill(&piece, with: item) }
        case .plan(let entry): if isOpen(entry.id) { piece.opened[entry.id] = "" }
        case .notice(let entry): piece.words = words(for: entry)
        default: break
        }
        return [piece]
      }
      if !hasOlder, !next.isEmpty, let parent = parentWords { next.insert(Piece(id: "parent", content: .divider(parent)), at: 0) }
      for index in next.indices { next[index].size = renderer.size }
      for key in wanted where pictures[key] == nil { Task { await thread.loadPicture(key) } }
      waiting = held(next)
      all = next
      let shown = Array(next[waiting...])
      if shown != pieces { apply(shown) }
      if isOpening, !blocks.isEmpty { openWhenReady() }
      fillLater()
    }

    /// Room for one of the two views that say what a running turn is at. They look at `activity` themselves.
    private func live(_ piece: Piece, _ id: String, _ name: String, height: Double, view: @escaping (InlineItem) -> some View) -> Piece {
      var piece = piece
      let item = (items[id] ?? nil) ?? InlineItem(id: id, name: name, height: height, view: view)
      items[id] = .some(item)
      fill(&piece, with: item)
      return piece
    }

    // MARK: Names

    private var server: Server? { model.server(thread.id.server) }

    /// A thread as it is called now, or was then, and the link that opens it.
    private func known(_ related: Related) -> (title: String?, link: URL?) {
      let server = related.environmentId.map { environment in model.servers.first { $0.environmentId == environment } } ?? self.server
      let found = server?.shell.threads[related.threadId]
      let link = found.flatMap { found in server?.environmentId.map { ThreadLink(environmentId: $0, threadId: found.id).url } }
      return (found?.title ?? related.title.flatMap { $0.isEmpty ? nil : $0 }, link)
    }

    private func name(_ endpoint: Entry.Endpoint) -> String {
      let agent = server?.agent(endpoint.agentId)
      guard let model = endpoint.model else { return agent?.name ?? endpoint.agentId }
      return agent?.models.first { $0.id == model }?.name ?? model
    }

    private func effort(_ choice: ModelChoice) -> String? {
      guard let option = server?.agent(choice.agentId)?.models.first(where: { $0.id == choice.model })?.options.first(where: \.isReasoning) else { return nil }
      let id = choice.options[option.id]?.string ?? option.choices.first(where: \.isDefault)?.id
      return option.choices.first { $0.id == id }?.label
    }

    /// "Sonnet → Opus High", with only what changed.
    private func words(_ change: Entry.ModelSwitch) -> String? {
      let efforts = (effort(change.from), effort(change.to))
      let changesModel = change.from.model != change.to.model || change.from.agentId != change.to.agentId
      guard changesModel || efforts.0 != efforts.1 else { return nil }
      func side(_ choice: ModelChoice, _ effort: String?) -> String {
        [changesModel ? name(Entry.Endpoint(agentId: choice.agentId, model: choice.model)) : nil, efforts.0 != efforts.1 ? effort : nil].compactMap(\.self).joined(separator: " ")
      }
      return "\(side(change.from, efforts.0)) → \(side(change.to, efforts.1))"
    }

    private func notes(on entry: Entry, continuesSteer: Bool) -> [Piece.Note] {
      var notes: [Piece.Note] = []
      let arrow = "arrow.turn.down.right"
      switch entry.delivery {
      case .failed: notes.append(.init(text: "Not sent", isBad: true))
      case .cancelled: notes.append(.init(symbol: arrow, text: "Cancelled", help: "Stopped before the agent confirmed reading this. It may not have been delivered.", isBad: true))
      case .unread:
        notes.append(.init(symbol: arrow, text: "Waiting to be read", help: "The agent reads this between steps, after a running command finishes."))
      case .steered: if !continuesSteer { notes.append(.init(symbol: arrow, text: "Sent while it worked", help: "Given to the turn that was running")) }
      case nil: break
      }
      if entry.sender == .t3Code { notes.append(.init(text: "Sent by T3 Code")) }
      if let change = entry.modelSwitch.flatMap(words) { notes.append(.init(text: change)) }
      return notes
    }

    private func words(movedFrom source: Related) -> Piece.Words {
      let from = source.environmentId.flatMap { environment in model.servers.first { $0.environmentId == environment }?.name }
      let link = known(source).link
      return .init(symbol: "laptopcomputer.and.arrow.down", text: "Thread moved from \(from ?? "another machine")", link: link, help: "Open the thread it was")
    }

    private func words(for entry: Entry) -> Piece.Words? {
      switch entry.mark {
      case .stopped(let reason):
        let by = entry.runId.flatMap { run in thread.detail.entries.last { $0.runId == run && $0.stopRequest != nil }?.stopRequest?.by }.map(known)
        let why = reason == "Stopped by user" ? "stopped by you" : reason == "Stopped by the provider" ? "stopped by the provider" : reason
        return .init(
          symbol: "stop.circle", text: (["Interrupted", why].filter { !$0.isEmpty }.joined(separator: " · ")) + (by?.title.map { " · \($0)" } ?? ""), link: by?.link, help: "Open the thread that stopped it")
      case .handoff(let from, let to):
        let names = from.map(name).joined(separator: ", ")
        return .init(symbol: "arrow.left.arrow.right", text: names.isEmpty ? "Continued with \(name(to))" : "\(names) → \(name(to))", isBad: entry.failed)
      case .fork(let source):
        let found = source.map(known)
        return .init(symbol: "arrow.triangle.branch", text: found?.title.map { "Forked from \($0)" } ?? "Forked from another conversation", link: found?.link, help: "Open the conversation it came from")
      case .created(let made):
        let found = known(made)
        return .init(symbol: "plus.bubble", text: found.title.map { "Created thread · \($0)" } ?? "Created a thread", link: found.link, help: "Open the thread")
      case nil: return nil
      }
    }

    /// A subagent opened in the main area says whose it is.
    private var parentWords: Piece.Words? {
      guard map != nil, let summary = server?.shell.threads[thread.id.id], summary.isChild, !summary.isSideChat, let parent = summary.parentId else { return nil }
      let found = known(Related(threadId: parent))
      return .init(symbol: "person.2", text: found.title.map { "Subagent of \($0)" } ?? "Subagent", link: found.link, help: "Open the thread that started it")
    }

    // MARK: Reading aloud

    private func read(from selection: NSRange) {
      guard let id = owner(of: selection.location), let answer = place(of: id), let storage = text.textStorage else { return }
      let rest = NSRange(location: selection.location, length: NSMaxRange(answer) - selection.location)
      Extensions.app.readAloud?(id, (storage.string as NSString).substring(with: rest).replacing("\u{FFFC}", with: ""))
    }

    /// Where an answer stands in the text.
    private func place(of id: String) -> NSRange? {
      var (place, answer) = (0, NSRange?.none)
      for (piece, length) in zip(pieces, lengths) {
        if piece.id.hasPrefix(id + "#") { answer = NSRange(location: answer?.location ?? place, length: (answer?.length ?? 0) + length) }
        place += length
      }
      return answer
    }

    private var lastSpoken: (id: String, end: Int)?

    /// Marks the sentence that is read aloud and keeps it in view.
    func follow(spoken: (entryId: String, sentence: String)?) {
      guard let spoken, let answer = place(of: spoken.entryId), let storage = text.textStorage else {
        lastSpoken = nil
        return text.mark(spoken: nil)
      }
      // What is said has no marks and its own spaces, so a few words of it have to do.
      let words = spoken.sentence.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
      let from = lastSpoken?.id == spoken.entryId ? max(answer.location, min(lastSpoken!.end, NSMaxRange(answer))) : answer.location
      let pattern = words.joined(separator: "\\s+")
      func find(from start: Int) -> NSRange? {
        let found = (storage.string as NSString).range(of: pattern, options: .regularExpression, range: NSRange(location: start, length: NSMaxRange(answer) - start))
        return found.location == NSNotFound ? nil : found
      }
      guard !words.isEmpty, let found = find(from: from) ?? find(from: answer.location) else { return text.mark(spoken: nil) }
      let isNew = lastSpoken?.end != NSMaxRange(found) || lastSpoken?.id != spoken.entryId
      lastSpoken = (spoken.entryId, NSMaxRange(found))
      text.mark(spoken: found)
      if isNew { reveal(found) }
    }

    /// The name a folded message goes by: the title the sender's thread has now, or had then.
    private func sender(of entry: Entry) -> Piece.Sender? {
      switch entry.sender {
      case .schedule: return .init(name: "Automation")
      case .workflow(let name): return .init(name: "Workflow started · \(name)")
      case .agent(let id, let environment, let title):
        let server = environment.map { environment in model.servers.first { $0.environmentId == environment } } ?? model.server(thread.id.server)
        let known = id.flatMap { server?.shell.threads[$0] }
        let link = known.flatMap { known in server?.environmentId.map { ThreadLink(environmentId: $0, threadId: known.id).url } }
        return .init(name: known?.title ?? title.flatMap { $0.isEmpty ? nil : $0 } ?? "Agent", link: link)
      case .t3Code, nil: return nil
      }
    }

    /// The place a person left may be in history that is not here yet.
    private func openWhenReady() {
      guard let place = leftAt, !pieces.contains(where: { $0.id == place.piece }) else { return open() }
      // It is being set into the text, and `put` opens then.
      if waiting > 0, all.contains(where: { $0.id == place.piece }) { return }
      guard seeking == nil else { return }
      seeking = Task { [weak self] in
        for _ in 0..<20 {
          guard let self, leftAt != nil, !all.contains(where: { $0.id == place.piece }), let cursor = thread.detail.olderCursor else { break }
          await thread.loadOlder()
          if thread.detail.olderCursor == cursor { break }
          // The view takes up what came in.
          try? await Task.sleep(for: .milliseconds(30))
        }
        guard let self else { return }
        seeking = nil
        if !all.contains(where: { $0.id == place.piece }) { leftAt = nil }
        if isOpening { refresh() }
      }
    }
    private var seeking: Task<Void, Never>?

    /// Goes to where a person wants to start reading.
    private func open() {
      isOpening = false
      updateMap()
      if let place = leftAt, let index = pieces.firstIndex(where: { $0.id == place.piece }) {
        leftAt = nil
        let y = text.top(ofCharacter: lengths[..<index].reduce(0, +)) - place.offset
        move(to: min(end, max(-scroll.contentInsets.top, y)))
        followsEnd = false
        return
      }
      leftAt = nil
      if Choices.shared.opensAtLastMessage { showLastMessage() } else { scrollToEnd() }
    }

    /// How many pieces at the top can wait: at first all but the last screens, later those that came in above.
    private func held(_ next: [Piece]) -> Int {
      if find?.isShown == true { return 0 }
      guard let first = pieces.first else {
        let last = next.lastIndex { if case .block(.user) = $0.content { true } else { false } } ?? next.count
        let reading = leftAt.flatMap { place in next.firstIndex { $0.id == place.piece } } ?? next.count
        return min(last, reading, Self.start(of: next, before: next.count, weighing: 5_000))
      }
      return next.firstIndex { $0.id == first.id } ?? 0
    }

    /// Where a stretch of pieces starts that ends at `end` and is about so many characters long.
    private static func start(of pieces: [Piece], before end: Int, weighing weight: Int) -> Int {
      var (index, left) = (end, weight)
      while index > 0, left > 0 {
        index -= 1
        left -= pieces[index].weight
      }
      return index
    }

    /// Sets the whole text beside the one on screen and then puts it in its place. Adding above what
    /// is there would lay out everything below it again, on the main thread.
    private func fillLater() {
      guard waiting > 0, filling == nil else { return }
      filling = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(50))
        while let self, waiting > 0 { await setWhole() }
        self?.filling = nil
      }
    }

    private func setWhole() async {
      let (parts, column) = (all, column)
      guard let (whole, drawn) = await typeset(parts, column), waiting > 0, column == self.column else { return }
      quietly { put(whole, parts, drawn) }
      // What came in since.
      refresh()
    }

    /// Sets a text a little at a time and lays it out away from the main thread. Nil when the size of the text changed meanwhile.
    private func typeset(_ parts: [Piece], _ width: Double) async -> (Typeset, [Int])? {
      let size = renderer.size
      let whole = Typeset(width: width)
      var drawn: [Int] = []
      let clock = ContinuousClock()
      var began = clock.now
      for part in parts {
        let text = renderer.render(part)
        whole.storage.append(text)
        drawn.append(text.length)
        guard clock.now - began > .milliseconds(3) else { continue }
        try? await Task.sleep(for: .milliseconds(6))
        guard !Task.isCancelled, size == renderer.size else { return nil }
        began = clock.now
      }
      await whole.lay()
      return size == renderer.size ? (whole, drawn) : nil
    }

    private func put(_ whole: Typeset, _ parts: [Piece], _ drawn: [Int]) {
      // Everything on screen is in both, so many characters further down.
      let shift = pieces.first.flatMap { first in parts.firstIndex { $0.id == first.id } }.map { drawn[..<$0].reduce(0, +) } ?? 0
      let reading = text.firstVisibleCharacter
      let offset = text.top(ofCharacter: reading) - scroll.contentView.bounds.minY
      let selected = text.selectedRange()
      text.adopt(whole)
      (pieces, lengths, waiting) = (parts, drawn, 0)
      text.fit()
      if selected.length > 0, NSMaxRange(selected) + shift <= whole.storage.length { text.setSelectedRange(NSRange(location: selected.location + shift, length: selected.length)) }
      placeItems()
      updateMap()
      if followsEnd { scrollToEnd() } else { move(to: min(end, max(-scroll.contentInsets.top, text.top(ofCharacter: reading + shift) - offset))) }
      if isOpening { openWhenReady() }
      Task { [find] in find?.refresh() }
    }

    private func fillNow() { if waiting > 0 { quietly { fill(from: 0) } } }

    private func fill(from index: Int) {
      guard index < waiting else { return }
      waiting = index
      apply(Array(all[index...]))
    }

    private func fill(_ piece: inout Piece, with item: InlineItem) {
      // Later, since a view may measure itself in the middle of being laid out.
      item.resized = { [weak self] in Task { self?.refresh() } }
      piece.content = .inline(item.id, name: item.name)
      piece.width = column
      piece.height = item.height
    }

    /// The view for a chunk that is one code block in a language some part draws.
    private func codeView(_ text: String, _ id: String) -> InlineItem? {
      guard !Extensions.app.codeViews.isEmpty, let first = text.first(where: { !$0.isWhitespace }), "`~$\\".contains(first) else { return nil }
      var (language, code) = ("", "")
      if let match = text.wholeMatch(of: /\s*(`{3,}|~{3,})[ \t]*(\w+)[^\n]*\n(.*?)\n?\1[ \t]*\s*/.dotMatchesNewlines()) {
        (language, code) = (match.2.lowercased(), String(match.3))
      } else if let match = text.wholeMatch(of: /\s*(?:\$\$(.+?)\$\$|\\\[(.+?)\\\])\s*/.dotMatchesNewlines()) {
        (language, code) = ("math", String(match.1 ?? match.2 ?? ""))
      }
      guard let make = Extensions.app.codeViews[language] else { return nil }
      // The code is part of the name, so a changed diagram is a new one.
      let id = "code:\(id):\(code.hashValue)"
      if items[id] == nil { items[id] = .some(make(code, id, thread)) }
      return items[id] ?? nil
    }

    /// Replaces only the pieces that changed, so a streaming answer leaves the rest of the text,
    /// its layout and any selection alone.
    private func apply(_ next: [Piece]) {
      guard let storage = text.textStorage else { return }
      let follow = followsEnd
      let (oldHeight, oldTop) = (text.frame.height, scroll.contentView.bounds.minY)
      var editEnd = 0
      storage.beginEditing()
      if next.count == pieces.count, zip(next, pieces).allSatisfy({ $0.id == $1.id }) {
        var location = 0
        for index in next.indices {
          if next[index] != pieces[index] {
            let drawn = renderer.render(next[index])
            storage.replaceCharacters(in: NSRange(location: location, length: lengths[index]), with: drawn)
            lengths[index] = drawn.length
            editEnd = location + drawn.length
          }
          location += lengths[index]
        }
      } else {
        let limit = min(next.count, pieces.count)
        var head = 0
        while head < limit, next[head] == pieces[head] { head += 1 }
        var tail = 0
        while tail < limit - head, next[next.count - 1 - tail] == pieces[pieces.count - 1 - tail] { tail += 1 }
        let drawn = next[head..<(next.count - tail)].map(renderer.render)
        let joined = NSMutableAttributedString()
        drawn.forEach(joined.append)
        let start = lengths[..<head].reduce(0, +)
        let replaced = lengths[head..<(lengths.count - tail)]
        storage.replaceCharacters(in: NSRange(location: start, length: replaced.reduce(0, +)), with: joined)
        lengths.replaceSubrange(replaced.indices, with: drawn.map(\.length))
        editEnd = tail > 0 ? start + joined.length : storage.length
      }
      storage.endEditing()
      pieces = next
      text.fit()
      placeItems()
      updateMap()
      Task { [find] in find?.refresh() }

      if follow {
        glideToEnd()
      } else if editEnd < storage.length, text.top(ofCharacter: editEnd) - (text.frame.height - oldHeight) <= oldTop {
        // The change was above what is on screen: keep what the reader sees in place.
        move(to: oldTop + text.frame.height - oldHeight)
      }
    }

    private func updateMap() {
      guard map != nil, waiting == 0 else { return }
      var stops: [ThreadMap.Stop] = []
      var place = 0
      starts = []
      for (piece, length) in zip(pieces, lengths) {
        if case .block(.user(let entry)) = piece.content {
          stops.append(.init(id: entry.id, question: entry.content.text))
          starts.append(place)
        }
        place += length
      }
      var next = stops.startIndex - 1
      for block in blocks {
        if case .user = block { next += 1 }
        if case .answer(let entry) = block, stops.indices.contains(next) { stops[next].answer = entry.content.text }
      }
      map?.show(stops)
      updatePlace()
    }

    /// Tells the map which message the reader is at.
    private func updatePlace() {
      guard let map else { return }
      map.stand(atEnd: followsEnd || end - scroll.contentView.bounds.minY < 120)
      guard waiting == 0, !starts.isEmpty else { return }
      let seen = text.firstVisibleCharacter + 1
      map.reach(end - scroll.contentView.bounds.minY < 30 ? starts.count - 1 : max(0, starts.partitioningIndex { $0 > seen } - 1))
    }

    /// The person's last message at the top, with the reply below it.
    private func showLastMessage() {
      if let last = pieces.last(where: { if case .block(.user) = $0.content { true } else { false } }) { show(message: last.id) }
    }

    private func show(message id: String) {
      guard let index = pieces.firstIndex(where: { $0.id == id }) else { return }
      let y = min(end, max(-scroll.contentInsets.top, text.top(ofCharacter: lengths[..<index].reduce(0, +)) - scroll.contentInsets.top - 12))
      move(to: y)
      followsEnd = y >= end - 30
      // Several short messages can share the last screen, where the place alone doesn't tell which was meant.
      if let stop = map?.stops.firstIndex(where: { $0.id == id }) { map?.reach(stop) }
    }

    private func placeItems() {
      let shown = items.values.compactMap(\.self)
      if !shown.isEmpty { text.place(Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { $1 })) }
    }

    // MARK: Scrolling

    private var end: Double {
      max(-scroll.contentInsets.top, text.frame.height + scroll.contentInsets.bottom - scroll.contentView.bounds.height)
    }

    private func scrollToEnd() { move(to: end) }

    // What an agent adds at the end slides in, as in T3. More can come while it does, so each frame
    // goes a part of the way that is left to wherever the end is then.
    private var gliding: CADisplayLink?
    private var glidedAt = 0.0
    private var isFolding = false
    /// For a test, whose window is never on screen: where each frame came to.
    private var glides: [Double]?

    private func glideToEnd() {
      let way = end - scroll.contentView.bounds.minY
      let isSeen = scroll.window?.occlusionState.contains(.visible) == true || glides != nil
      guard isSeen, !isOpening, !isFolding, !Motion.isReduced, thread.detail.activeRun != nil, way > 1, way < scroll.contentView.bounds.height,
        let screen = scroll.window?.screen ?? NSScreen.main
      else { return scrollToEnd() }
      guard gliding == nil else { return }
      let link = screen.displayLink(target: self, selector: #selector(glide))
      (gliding, glidedAt) = (link, 0)
      link.add(to: .main, forMode: .common)
    }

    @objc private func glide(_ link: CADisplayLink) {
      let y = scroll.contentView.bounds.minY
      guard followsEnd else { return stopGliding() }
      let time = glidedAt == 0 ? link.duration : min(link.targetTimestamp - glidedAt, 1 / 30)
      glidedAt = link.targetTimestamp
      let next = Glide.next(from: y, to: end, after: time)
      glides?.append(next)
      if next == end { return scrollToEnd() }
      quietly {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: next))
        scroll.reflectScrolledClipView(scroll.contentView)
      }
      readingTop = next
    }

    private func stopGliding() {
      gliding?.invalidate()
      gliding = nil
    }

    /// Puts a place in the middle, unless it is well in view already.
    private func reveal(_ range: NSRange) {
      let y = text.top(ofCharacter: range.location)
      let (top, height) = (scroll.contentView.bounds.minY + scroll.contentInsets.top, scroll.contentView.bounds.height - scroll.contentInsets.top - scroll.contentInsets.bottom)
      if y > top + 50, y < top + height - 40 { return }
      let target = min(end, max(-scroll.contentInsets.top, y - scroll.contentInsets.top - height / 2))
      move(to: target)
      followsEnd = target >= end - 30
    }

    private func move(to y: Double) {
      stopGliding()
      quietly {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
      }
      readingTop = y
      updatePlace()
    }

    /// Moves that come from this are not taken for a person's scrolling.
    private func quietly(_ change: () -> Void) {
      let wasMoving = isMoving
      isMoving = true
      change()
      isMoving = wasMoving
      knownEnd = end
    }

    private var isMoving = false

    /// The end as it was when the position was last judged.
    private var knownEnd = 0.0

    @objc private func scrolled() {
      guard !isMoving, scroll.frame.size == fittedSize else { return }
      let y = scroll.contentView.bounds.minY
      // Someone who goes on scrolling down has not turned away from the end that is still coming up.
      let keepsFollowing = gliding != nil && y >= readingTop
      readingTop = y
      // Growing text and resizing move the view too. Only a person's own scrolling, with the end
      // where it was, says whether they want to follow it.
      defer { knownEnd = end }
      guard end == knownEnd else { return }
      followsEnd = keepsFollowing || y >= end - 30
      if map != nil { updatePlace() }
      if hasOlder, waiting == 0, y < 2 * scroll.contentView.bounds.height, !thread.isLoadingOlder, thread.olderProblem == nil { Task { await thread.loadOlder() } }
    }

    // MARK: Clicks

    func textView(_ view: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
      guard let url = link as? URL else { return true }
      guard let action = TranscriptAction(url) else {
        // A picture in an answer is a file with a file's menu, but a click shows it large, like any other picture.
        let key = "file:" + url.path(percentEncoded: false)
        if view.textStorage?.attribute(.attachment, at: index, effectiveRange: nil) != nil, pictures[key] != nil {
          showPicture(key)
          return true
        }
        model.open(link: url)
        return true
      }
      let entry = thread.detail.entries.last { $0.id == action.value }
      // These show something beside the thread, which only the main window has room for.
      if [.diff, .edit, .thread, .implementElsewhere].contains(action.kind), view.window.map(SideWindow.isOne) == true {
        model.destination = .thread(thread.id)
        NSApp.windows.first { $0.frameAutosaveName == "main" }?.makeKeyAndOrderFront(nil)
      }
      switch action.kind {
      case .toggle: toggle(action.value)
      case .diff: if let turn = Int(action.value) { model.show(.changes(threadId: thread.id.id, turn: turn)) }
      case .copy: if let entry { model.copy(entry.content.text); tick(entry.id) }
      case .reply: if let entry { reply(to: entry) }
      case .savePlan: if let entry { save(plan: entry) }
      case .attachment:
        if let file = files(action.value) { Glance.show(file, of: thread, model) }
      case .edit: model.rewinding = entry
      case .implement: if let entry { model.implement(entry, in: thread) }
      case .implementElsewhere: if let entry { model.implementElsewhere(entry, from: thread) }
      case .fork: model.fork(thread, after: action.value)
      case .custom:
        let parts = action.value.split(separator: " ", maxSplits: 1).map(String.init)
        if parts.count == 2, let entry = thread.detail.entries.last(where: { $0.id == parts[1] }) {
          Extensions.app.messageActions.first { $0.id == parts[0] }?.act(entry, thread)
        }
      case .thread: model.show(.thread(action.value, title: model.server(thread.id.server)?.shell.threads[action.value]?.title))
      case .play:
        if let file = files(action.value) { Extensions.app.playAttachment?(file, model) }
      case .picture: showPicture(action.value)
      }
      return true
    }

    /// Those of the same message come along, for the arrow keys.
    private func showPicture(_ key: String) {
      let all = gallery(with: key).filter { pictures[$0] != nil }
      let items = all.compactMap { key -> Glance.Item? in
        let name = name(of: key)
        guard let image = pictures[key], let data = thread.pictureData[key], let file = try? Glance.keep(data, as: name) else { return nil }
        return Glance.Item(file, title: name, image: image) { [weak self] in self?.place(ofPicture: key) }
      }
      Glance.show(items, at: all.firstIndex(of: key) ?? 0)
    }

    /// Where a picture stands on the screen, if it is in sight.
    private func place(ofPicture key: String) -> NSRect? {
      guard let storage = text.textStorage, let layout = text.layoutManager, let container = text.textContainer, let window = text.window else { return nil }
      var found: NSRange?
      storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
        guard value != nil, let url = storage.attribute(.link, at: range.location, effectiveRange: nil) as? URL else { return }
        if (TranscriptAction(url)?.value ?? "file:" + url.path(percentEncoded: false)) == key { (found, stop.pointee) = (range, true) }
      }
      guard let found else { return nil }
      var frame = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: found, actualCharacterRange: nil), in: container)
      frame = frame.offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
      return frame.intersects(text.visibleRect) ? window.convertToScreen(text.convert(frame, to: nil)) : nil
    }

    private func files(_ id: String) -> Entry.Attachment? {
      for case .user(let entry) in blocks {
        if case .user(_, let files) = entry.content, let file = files.first(where: { $0.id == id }) { return file }
      }
      return nil
    }

    private func gallery(with key: String) -> [String] {
      for block in blocks {
        let keys: [String] =
          switch block {
          case .user(let entry): if case .user(_, let files) = entry.content { files.filter(\.isImage).map { "attachment:\($0.id)" } } else { [] }
          case .work(let stretch): stretch.entries.compactMap { $0.work?.image.map { "file:\($0)" } }
          case .answer(let entry), .plan(let entry): Markdown.files(in: entry.content.text)
          default: []
          }
        if keys.contains(key) { return keys.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
      }
      return [key]
    }

    /// What was copied last, which its button shows for a moment.
    private var copied: String?

    private func tick(_ id: String) {
      copied = id
      refresh()
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(1.5))
        guard let self, copied == id else { return }
        copied = nil
        refresh()
      }
    }

    private func reply(to entry: Entry) {
      guard let answer = place(of: entry.id), let storage = text.textStorage, let environment = server?.environmentId, let message = entry.messageId else { return }
      let words = (storage.string as NSString).substring(with: answer) as NSString
      let start = words.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted).location
      guard start != NSNotFound else { return }
      let end = words.rangeOfComposedCharacterSequence(at: min(words.length - 1, start + 300)).location
      guard let opening = Quote(NSRange(location: start, length: max(1, end - start)), of: words as String, environmentId: environment, threadId: thread.id.id, messageId: message) else { return }
      model.attach(DraftContext(replyTo: opening, entryId: entry.id))
    }

    private func save(plan: Entry) {
      guard let window = text.window, !AppModel.isStudio else { return }
      let panel = NSSavePanel()
      let text = plan.content.text
      panel.nameFieldStringValue = Self.fileName(ofPlan: text)
      if let folder, server?.isThisMac == true { panel.directoryURL = URL(filePath: folder) }
      panel.beginSheetModal(for: window) { response in
        guard response == .OK, let target = panel.url else { return }
        do { try Data((text.hasSuffix("\n") ? text : text + "\n").utf8).write(to: target, options: .atomic) } catch {
          NSAlert(error: error).beginSheetModal(for: window, completionHandler: nil)
        }
      }
    }

    /// "Rate limits for search" becomes `rate-limits-for-search.md`.
    static func fileName(ofPlan plan: String) -> String {
      let heading = plan.firstMatch(of: /(?m)^#{1,6}\s+(.+)$/).map { String($0.1) } ?? "plan"
      let words = heading.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
      return (words.isEmpty ? "plan" : String(words.prefix(60))) + ".md"
    }

    private func name(of picture: String) -> String {
      for case .user(let entry) in blocks {
        if case .user(_, let attachments) = entry.content, let match = attachments.first(where: { "attachment:\($0.id)" == picture }) { return match.name }
      }
      let path = picture.hasPrefix("file:") ? (picture.dropFirst(5) as Substring).split(separator: "/").last : nil
      return path.map(String.init) ?? "Picture"
    }

    private func owner(of character: Int) -> String? {
      var end = 0
      for (piece, length) in zip(pieces, lengths) {
        end += length
        if character < end { return piece.id.split(separator: "#").first.map(String.init) }
      }
      return nil
    }

    /// The selection as a quote, when it lies within one answer.
    private func quote(_ selection: NSRange) -> Quote? {
      guard selection.length > 0, let storage = text.textStorage, model.selectedThread?.ref == thread.id,
        let environment = model.server(thread.id.server)?.environmentId,
        let id = owner(of: selection.location), id == owner(of: NSMaxRange(selection) - 1),
        case let entry? = thread.detail.entries.last(where: { $0.id == id }), case .assistant = entry.content, let message = entry.messageId
      else { return nil }
      guard let answer = place(of: id) else { return nil }
      return Quote(
        NSRange(location: selection.location - answer.location, length: selection.length),
        of: (storage.string as NSString).substring(with: answer), environmentId: environment, threadId: thread.id.id, messageId: message)
    }

    func toggle(_ id: String, moves: Bool = true) {
      if loading.remove(id) != nil { return }
      // Names with a colon are of several steps, which have nothing of their own to load.
      if !opened.contains(id), thread.outputs[id] == nil, thread.detail.entries.last(where: { $0.id == id })?.work != nil {
        loading.insert(id)
        Task { await thread.loadOutput(of: id) }
        // Mostly it is here in a moment. Waiting for it lets the step open once, at its full height.
        Task { [weak self] in
          for _ in 0..<12 where self?.thread.outputs[id]?.isEmpty != false { try? await Task.sleep(for: .milliseconds(10)) }
          guard let self, loading.remove(id) != nil else { return }
          outputs = thread.outputs
          fold(id, moves: moves)
        }
        return
      }
      fold(id, moves: moves)
    }

    /// The steps that open as soon as what they put out is here.
    private var loading: Set<String> = []

    private func fold(_ id: String, moves: Bool) {
      if opened.remove(id) == nil { opened.insert(id) }
      followsEnd = false
      if moves { moving { refresh() } } else { refresh() }
    }

    /// Makes a change that opens or folds something, with what is below sliding along.
    private func moving(_ change: () -> Void) {
      isFolding = true
      defer { isFolding = false }
      guard let before = FoldMove.before(scroll, text) else { return change() }
      change()
      // Folded from its lower end, it would leave the reader at something further on.
      let (top, lost) = (scroll.contentView.bounds.minY, before.height - text.frame.height)
      if lost > 1, top == before.seen.minY, let start = Lines.commonEnd(before.characters, Array(text.string.utf16)), start < text.textStorage?.length ?? 0,
        text.top(ofCharacter: start) < top + scroll.contentInsets.top {
        move(to: min(end, max(-scroll.contentInsets.top, top - lost)))
      }
      FoldMove.run(from: before, scroll, text) { [text] in text.top(ofCharacter: $0) }
    }

    func studio(_ step: String) {
      switch step {
      case "top":  // As a person would, so it also loads older history.
        knownEnd = end
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
      case "end": followsEnd = true; scrollToEnd()
      case "open":
        for case .work(let stretch) in blocks where stretch.fold != nil && !opened.contains(stretch.id) { toggle(stretch.id, moves: false) }
      case "fold":  // The last one, as a click does it.
        for case .work(let stretch) in blocks.reversed() where stretch.fold != nil { return toggle(stretch.id) }
      case "steps":  // And the first step of each kind.
        for case .work(let stretch) in blocks {
          var seen: Set<Work.Action> = []
          for case .steps(let entries) in stretch.rows {
            if entries.count > 1 { toggle(BlockRenderer.group(entries), moves: false) }
            for entry in entries { if let action = entry.work?.action, seen.insert(action).inserted { toggle(entry.id, moves: false) } }
          }
        }
        if case .live(_, let entries)? = blocks.last, !entries.isEmpty { toggle(BlockRenderer.group(entries), moves: false) }
      case "scroll": Studio.measureScroll(scroll)
      case "picture":  // The last one, as a click does it.
        var last: (URL, Int)?
        text.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.textStorage?.length ?? 0)) { value, range, _ in
          if value != nil, let url = text.textStorage?.attribute(.link, at: range.location, effectiveRange: nil) as? URL, url.scheme == nil || url.isFileURL || TranscriptAction(url)?.kind == .picture { last = (url, range.location) }
        }
        if let last { _ = textView(text, clickedOnLink: last.0, at: last.1) } else { print("no picture") }
      case "glide":  // Once to let it glide unseen, and again to tell where it has been.
        if let glides { print("glide:", glides.map { Int($0) }, "end", Int(end), "at", Int(scroll.contentView.bounds.minY), "still going", gliding != nil) }
        glides = []
      case "up":  // A person scrolls up a bit.
        knownEnd = end
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY - 60))
      case "point":  // At the first message a person wrote, then its answer.
        if let index = pieces.firstIndex(where: { $0.footer != nil }) {
          text.point(at: NSPoint(x: text.textContainerOrigin.x + 40, y: text.top(ofCharacter: lengths[..<index].reduce(0, +)) + 10))
        }
      case "quote", "ask":  // The first words of the last answer.
        guard let index = pieces.lastIndex(where: { if case .answer = $0.content { true } else { false } }) else { return print("no answer") }
        text.setSelectedRange(NSRange(location: lengths[..<index].reduce(0, +), length: min(40, lengths[index])))
        text.menu(for: NSEvent())?.items.forEach { print("menu:", $0.title) }
        if let quote = quote(text.selectedRange()) { text.act(quote, step == "ask") } else { print("nothing to quote") }
      case "code":
        var place = 0
        text.textStorage?.enumerateAttribute(.codeToCopy, in: NSRange(location: 0, length: text.textStorage!.length)) { value, range, stop in
          if value != nil { (place, stop.pointee) = (range.location, true) }
        }
        text.point(at: NSPoint(x: text.textContainerOrigin.x + 40, y: text.top(ofCharacter: place) + 8))
      case "code-all": text.studioCode()
      case let step where step.hasPrefix("select-"): text.studioSelect(String(step.dropFirst(7)))
      case "links":
        text.textStorage?.enumerateAttribute(.link, in: NSRange(location: 0, length: text.textStorage!.length)) { value, _, _ in if let url = value as? URL { print(url) } }
      case let step where step.hasPrefix("o2://"): _ = URL(string: step).map { textView(text, clickedOnLink: $0, at: 0) }
      case "turns": print("turns", thread.detail.runs.values.sorted { $0.ordinal < $1.ordinal }.map { "\(Int($0.ordinal)) \($0.status)" }, "shown", thread.blocks.compactMap { if case .user(let entry) = $0 { String(entry.content.text.prefix(30)) } else { nil } })
      case "size": print("characters", text.textStorage?.length ?? 0, "height", Int(text.frame.height), "blocks", blocks.count)
      default: print("unknown transcript step \(step)")
      }
    }
  }
}

extension Array {
  /// The first index whose element answers yes, in an array where all after it do too.
  func partitioningIndex(_ isAfter: (Element) -> Bool) -> Int {
    var (low, high) = (0, count)
    while low < high {
      let middle = (low + high) / 2
      if isAfter(self[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}
