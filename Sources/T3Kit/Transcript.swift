import Foundation

/// A thread's entries, grouped the way they are read: a message, the work it led to, the answer.
public enum Block: Identifiable, Equatable, Sendable {
  case user(Entry)
  case work(Stretch)
  /// What a running turn is at. Without entries the agent is thinking.
  case live(id: String, [Entry])
  /// Stands at the top of a running turn.
  case working(run: String, since: Date?)
  case answer(Entry)
  case plan(Entry)
  /// Something an agent made to be looked at, such as a chart.
  case visual(Entry)
  /// `turn` counts from 1 and names the diff to open.
  case changes(id: String, files: [Entry.File], turn: Int?)
  case error(Entry)
  case notice(Entry)
  /// Offers to go on with the last turn, which was cut short.
  case resume(runId: String)

  public var id: String {
    switch self {
    case .user(let entry), .answer(let entry), .plan(let entry), .visual(let entry), .error(let entry), .notice(let entry): entry.id
    case .work(let stretch): stretch.id
    case .live(let id, _): "live:\(id)"
    case .working(let run, _): "working:\(run)"
    case .changes(let id, _, _): id
    case .resume(let run): "resume:\(run)"
    }
  }
}

/// Commands, edits, thoughts and remarks that follow one another.
public struct Stretch: Equatable, Sendable {
  public var id: String
  public var entries: [Entry]
  /// The line a finished turn hides them behind: "Worked for 2m 14s".
  public var fold: String?

  public init(id: String, entries: [Entry], fold: String? = nil) { (self.id, self.entries, self.fold) = (id, entries, fold) }

  public enum Row: Equatable, Sendable {
    /// Steps that are told in one line. A single one tells itself.
    case steps([Entry])
    case agents([Entry])
    case other(Entry)
  }

  public var rows: [Row] {
    var rows: [Row] = []
    for entry in entries {
      if entry.work != nil {
        if case .steps(let before) = rows.last { rows[rows.count - 1] = .steps(before + [entry]) } else { rows.append(.steps([entry])) }
      } else if case .subagent = entry.content {
        if case .agents(let before) = rows.last { rows[rows.count - 1] = .agents(before + [entry]) } else { rows.append(.agents([entry])) }
      } else {
        rows.append(.other(entry))
      }
    }
    return rows
  }
}

public enum Transcript {
  /// How much of an agent's work is in the way of reading.
  public enum ToolCalls: String, CaseIterable, Sendable { case all = "showAll", failures = "hideSuccessful", none = "hideAll", answersOnly = "zen" }

  /// Leaves out what the person doesn't want to see. Errors and questions always stay.
  public static func blocks(_ blocks: [Block], showing toolCalls: ToolCalls, isRunning: Bool = false) -> [Block] {
    if toolCalls == .all { return blocks }
    let question = blocks.lastIndex { if case .user = $0 { true } else { false } } ?? -1
    func left(_ entries: [Entry]) -> [Entry] { entries.filter { !$0.isToolCall || toolCalls == .failures && !$0.succeeded } }
    return blocks.enumerated().compactMap { index, block in
      switch block {
      case .work(var stretch):
        if toolCalls == .answersOnly { return nil }
        stretch.entries = left(stretch.entries)
        return stretch.entries.isEmpty ? nil : .work(stretch)
      // The line stays, since it also says that the agent is busy.
      case .live(let id, let entries): return .live(id: id, toolCalls == .answersOnly ? [] : left(entries))
      // What an agent says while it still works is not its answer yet.
      case .answer: return toolCalls == .answersOnly && isRunning && index > question ? nil : block
      default: return block
      }
    }
  }

  public static func blocks(_ detail: ThreadDetail) -> [Block] {
    let entries = detail.visibleEntries
    let active = detail.activeRun
    let last = detail.runs.values.filter { !$0.isQueued }.max { $0.ordinal < $1.ordinal }
    var blocks: [Block] = []
    var index = 0
    var isShown = false
    while index < entries.count {
      let runId = entries[index].runId
      var end = index
      while end < entries.count, entries[end].runId == runId { end += 1 }
      let run = runId.flatMap { detail.runs[$0] }
      if let run, run.id == active?.id {
        running(entries[index..<end], run: run, isFirst: !isShown, isWaiting: !detail.pending.isEmpty, into: &blocks)
        isShown = true
      } else {
        finished(entries[index..<end], run: run, isLast: run != nil && run?.id == last?.id, into: &blocks)
      }
      index = end
    }
    // Nothing of it has come in yet.
    if let active, !isShown { running([], run: active, isFirst: true, isWaiting: !detail.pending.isEmpty, into: &blocks) }
    if active == nil, let run = detail.resumableRun { blocks.append(.resume(runId: run.id)) }
    return blocks
  }

  /// What an entry is when it stands for itself, or nil for one that belongs to the work.
  private static func alone(_ entry: Entry) -> Block? {
    switch entry.content {
    case .user: .user(entry)
    case .plan: .plan(entry)
    case .error: .error(entry)
    case .notice: .notice(entry)
    case .tool where entry.visual != nil: .visual(entry)
    default: nil
    }
  }

  private static func isSeen(_ entry: Entry) -> Bool {
    switch entry.content {
    case .approval, .question, .secret, .moveRequest, .linkRequest, .feedbackRequest: false  // Shown above the composer while they wait.
    case .checkpoint: false
    case .reasoning(let text), .assistant(let text), .notice(let text): !text.isEmpty
    case .command: entry.title != "Workspace ready"
    default: true
    }
  }

  private static func running(_ entries: ArraySlice<Entry>, run: Run, isFirst: Bool, isWaiting: Bool, into blocks: inout [Block]) {
    var work: [Entry] = []
    var hasHeading = !isFirst
    func heading() {
      if !hasHeading { blocks.append(.working(run: run.id, since: run.startedAt)) }
      hasHeading = true
    }
    func flush() {
      if let first = work.first { blocks.append(.work(Stretch(id: "work:\(first.id)", entries: work))) }
      work = []
    }
    let seen = entries.filter(isSeen)
    for entry in seen {
      if case .user = entry.content { flush(); blocks.append(.user(entry)); continue }
      heading()
      if case .assistant = entry.content {
        flush()
        blocks.append(.answer(entry))
      } else if let block = alone(entry) {
        flush()
        blocks.append(block)
      } else {
        work.append(entry)
      }
    }
    heading()
    // The steps at the very end are what the agent is at, unless the last one went wrong.
    let tail = Array(work.reversed().prefix { $0.work != nil }.reversed())
    let goesOn = tail.last.map { $0.isRunning || $0.work?.failed == false } ?? false
    if goesOn, !(isWaiting && tail.allSatisfy { !$0.isRunning }) {
      work.removeLast(tail.count)
      flush()
      blocks.append(.live(id: tail[0].id, tail))
      return
    }
    flush()
    let isWriting = if case .assistant = seen.last?.content { seen.last?.isStreaming == true } else { false }
    let isCompacting = seen.last.map { $0.isCompaction && $0.isRunning } ?? false
    if !isWaiting, !isWriting, !isCompacting { blocks.append(.live(id: run.id, [])) }
  }

  private static func finished(_ entries: ArraySlice<Entry>, run: Run?, isLast: Bool, into blocks: inout [Block]) {
    let seen = entries.filter(isSeen)
    let wasStopped = run.map { ["interrupted", "cancelled"].contains($0.status) } ?? false
    // Once a turn is done, only its last message is the answer. Remarks before it fold into the work.
    let answer = seen.last { if case .assistant = $0.content { !$0.isShownMidway } else { false } }
    let compaction = seen.last(where: \.isCompaction)?.id
    // A turn that was just stopped stays open until the next one.
    let isOpen = wasStopped && isLast

    func stays(_ entry: Entry) -> Bool {
      if entry.id == answer?.id || entry.id == compaction || entry.isShownMidway { return true }
      switch entry.content {
      case .plan, .error: return true
      case .notice: return entry.isLasting
      case .tool: return entry.visual != nil
      default: return isOpen
      }
    }

    var isFirst = true
    var segment: [Entry] = []
    var steer: Entry?
    func flush() {
      defer { segment = [] }
      guard !segment.isEmpty else { return }
      let folded = segment.filter { !stays($0) }
      if let first = folded.first {
        blocks.append(.work(Stretch(id: "work:\(first.id)", entries: folded, fold: fold(segment, run: run, steer: steer, wasStopped: wasStopped))))
      }
      isFirst = false
      var work: [Entry] = []
      func flushWork() {
        if let first = work.first { blocks.append(.work(Stretch(id: "work:\(first.id)", entries: work))) }
        work = []
      }
      for entry in segment where stays(entry) {
        if case .assistant = entry.content {
          flushWork()
          blocks.append(.answer(entry))
        } else if let block = alone(entry) {
          flushWork()
          blocks.append(block)
        } else {
          work.append(entry)
        }
      }
      flushWork()
    }
    for entry in seen {
      if case .user = entry.content {
        flush()
        blocks.append(.user(entry))
        if !isFirst { steer = entry }
      } else {
        segment.append(entry)
      }
    }
    flush()
    let changed = entries.last { if case .checkpoint = $0.content { true } else { false } }
    if case .checkpoint(let files)? = changed?.content, !files.isEmpty, let id = entries.last?.id {
      blocks.append(.changes(id: "changes:\(id)", files: files, turn: run.map { Int($0.ordinal) }))
    }
  }

  /// What was done after a message to a running turn is told apart from what came before.
  private static func fold(_ entries: [Entry], run: Run?, steer: Entry?, wasStopped: Bool) -> String {
    if let steer {
      let end = entries.compactMap { $0.completedAt ?? $0.startedAt }.max()
      let time = steer.startedAt.flatMap { start in end.map { $0.timeIntervalSince(start) } }
      return time.map { "Continued for \(format(duration: $0))" } ?? "Continued"
    }
    let time = run.flatMap { run in run.startedAt.flatMap { start in run.completedAt.map { $0.timeIntervalSince(start) } } }
    if wasStopped { return time.map { "You stopped after \(format(duration: $0))" } ?? "You stopped this response" }
    return time.map { "Worked for \(format(duration: $0))" } ?? "Worked"
  }

  /// "8s", "2m 14s", "1h 3m".
  public static func format(duration: TimeInterval) -> String {
    let seconds = max(0, Int(duration.rounded()))
    if seconds < 60 { return "\(seconds)s" }
    if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
    return "\(seconds / 3600)h \(seconds % 3600 / 60)m"
  }
}

extension Entry {
  /// A command, an edit, a search or another tool, as opposed to a thought, a remark or a subagent.
  var isToolCall: Bool {
    switch content {
    case .command, .fileChange, .search, .tool: true
    default: false
    }
  }

  var succeeded: Bool {
    !failed && !isRunning && work?.failed != true
  }
}
