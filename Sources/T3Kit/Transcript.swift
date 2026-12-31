import Foundation

/// A thread's entries, grouped the way they are read: a message, the work it led to, the answer.
public enum Block: Identifiable, Equatable, Sendable {
  case user(Entry)
  /// Commands, edits and thoughts. A finished turn folds them behind "Worked for 2m 14s".
  case work(id: String, entries: [Entry], duration: TimeInterval?, isRunning: Bool)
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
    case .work(let id, _, _, _), .changes(let id, _, _): id
    case .resume(let run): "resume:\(run)"
    }
  }
}

public enum Transcript {
  public static func blocks(_ detail: ThreadDetail) -> [Block] {
    let entries = detail.visibleEntries
    var blocks: [Block] = []
    var index = 0
    while index < entries.count {
      let runId = entries[index].runId
      var end = index
      while end < entries.count, entries[end].runId == runId { end += 1 }
      turn(entries[index..<end], run: runId.flatMap { detail.runs[$0] }, into: &blocks)
      index = end
    }
    if detail.activeRun == nil, let run = detail.resumableRun { blocks.append(.resume(runId: run.id)) }
    return blocks
  }

  private static func turn(_ entries: ArraySlice<Entry>, run: Run?, into blocks: inout [Block]) {
    let isRunning = run?.isActive ?? false
    // Once a turn is done, only its last message is the answer. Remarks before it fold into the work.
    let answer = isRunning ? nil : entries.last { if case .assistant = $0.content { true } else { false } }
    var work: [Entry] = []
    var changed: [Entry.File] = []

    func flush() {
      defer { work = [] }
      guard let first = work.first else { return }
      let duration = run.flatMap { run in run.startedAt.flatMap { start in run.completedAt.map { $0.timeIntervalSince(start) } } }
      blocks.append(.work(id: "work:\(first.id)", entries: work, duration: duration, isRunning: isRunning))
    }

    for entry in entries {
      switch entry.content {
      case .user:
        flush()
        blocks.append(.user(entry))
      case .assistant(let text):
        if entry.id == answer?.id || isRunning {
          guard !text.isEmpty else { continue }
          flush()
          blocks.append(.answer(entry))
        } else {
          work.append(entry)
        }
      case .plan:
        flush()
        blocks.append(.plan(entry))
      case .error:
        flush()
        blocks.append(.error(entry))
      case .notice(let text):
        guard !text.isEmpty else { continue }
        flush()
        blocks.append(.notice(entry))
      case .checkpoint(let files): changed = files
      case .approval, .question, .secret: continue  // Shown above the composer while they wait.
      case .tool where entry.visual != nil:
        flush()
        blocks.append(.visual(entry))
      case .reasoning(let text) where text.isEmpty: continue
      case .command where entry.title == "Workspace ready": continue
      default: work.append(entry)
      }
    }
    flush()
    if !changed.isEmpty, let id = entries.last?.id { blocks.append(.changes(id: "changes:\(id)", files: changed, turn: run.map { Int($0.ordinal) })) }
  }

  /// "8s", "2m 14s", "1h 3m".
  public static func format(duration: TimeInterval) -> String {
    let seconds = max(0, Int(duration.rounded()))
    if seconds < 60 { return "\(seconds)s" }
    if seconds < 3600 { return "\(seconds / 60)m \(seconds % 60)s" }
    return "\(seconds / 3600)h \(seconds % 3600 / 60)m"
  }
}
