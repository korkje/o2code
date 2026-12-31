import Foundation
import O2Core
import SwiftTerm
import T3Kit

struct Launch {
  let thread: String
  let root: String
  let worktree: String?
  var cwd: String { worktree ?? root }

  func request(_ id: String, summary: JSON?) -> [String: JSON] {
    let path = summary == nil ? worktree : summary?["worktreePath"]?.string
    var env = ["T3CODE_PROJECT_ROOT": JSON.string(root)]
    env["T3CODE_WORKTREE_PATH"] = path.map(JSON.string)
    return [
      "threadId": .string(thread), "terminalId": .string(id), "env": .object(env),
      "cwd": .string(summary?["cwd"]?.string ?? cwd), "worktreePath": path.map(JSON.string) ?? .null
    ]
  }
}

struct Cursor {
  var sequence: Int?
  var generation: String?

  var fields: [String: JSON] {
    guard let sequence, let generation else { return [:] }
    return ["afterSequence": .number(Double(sequence)), "sessionGeneration": .string(generation)]
  }

  mutating func snapshot(_ value: JSON) -> Bool {
    let incremental = value["incremental"]?.bool == true && generation != nil &&
      generation == value["sessionGeneration"]?.string && sequence != nil
    sequence = value["sequence"]?.int
    generation = value["sessionGeneration"]?.string
    return incremental
  }

  mutating func accepts(_ event: JSON) -> Bool {
    if let next = event["sequence"]?.int {
      if let sequence, next <= sequence { return false }
      sequence = next
    } else {
      sequence = nil
    }
    return true
  }
}

nonisolated func writes(_ text: String) -> [[String: JSON]] {
  guard !text.isEmpty else { return [] }
  let units = Array(text.utf16)
  let phase = text.hasPrefix("\u{1b}[200~") && text.hasSuffix("\u{1b}[201~") ? "bracketedPaste" : "plainWrite"
  var result = [[String: JSON]]()
  var start = 0
  while start < units.count {
    var end = min(start + 65_536, units.count)
    if end < units.count && (0xd800...0xdbff).contains(units[end - 1]) { end -= 1 }
    var fields = ["data": JSON.string(String(decoding: units[start..<end], as: UTF16.self))]
    if units.count > 65_536 {
      fields[phase] = start == 0 ? "start" : end == units.count ? "end" : "continue"
    }
    result.append(fields)
    start = end
  }
  return result
}

@Observable final class Session: Identifiable {
  let id: String
  var label: String
  var status = "connecting"
  var problem: String?
  var attempt = 0
  @ObservationIgnored var screen: Screen?
  @ObservationIgnored weak var model: AppModel?
  @ObservationIgnored weak var tabs: Tabs?
  private let launch: [String: JSON]
  /// The folder the shell started in, which paths in its output are read from.
  var cwd: String { launch["cwd"]?.string ?? "" }
  private let target: [String: JSON]
  @ObservationIgnored private var cursor = Cursor()
  private let parser = Parser()
  private var pid: Int?
  private(set) var connection: Connection?
  private var writer: Task<Void, Never>?
  private var sizing: Task<Void, Never>?
  private var restart = false
  private var attached = false

  init(_ id: String, launch: Launch, summary: JSON?) {
    self.id = id
    self.launch = launch.request(id, summary: summary)
    target = ["threadId": .string(launch.thread), "terminalId": .string(id)]
    label = terminalNumber(id).map { "Terminal \($0)" } ?? id
    rename(summary)
  }

  func rename(_ value: JSON?) {
    if let name = value?["label"]?.string, !name.isEmpty { label = name }
  }

  func retry(restart: Bool = false) {
    self.restart = restart
    attempt += 1
  }

  func follow(_ connection: Connection, view: Screen) async {
    self.connection = connection
    status = "connecting"
    problem = nil
    var request = launch
    if restart {
      request["restartIfNotRunning"] = true
    } else if attached {
      request["resume"] = true
      request.merge(cursor.fields) { _, new in new }
    }
    if let capacity = view.viewport?.capacity { request.merge(grid(capacity)) { _, new in new } }
    do {
      try await connection.stream("terminal.attach", .object(request)) { batch in
        for event in batch {
          try Task.checkCancellation()
          try await self.receive(event, view: view)
        }
      }
      if !Task.isCancelled && status == "running" { problem = "The connection ended." }
    } catch {
      if !Task.isCancelled { problem = terminalFailure(error) }
    }
  }

  private func receive(_ event: JSON, view: Screen) async throws {
    let type = event["type"]?.string
    var next = cursor
    if let snapshot = event["snapshot"], type == "snapshot" || type == "restarted" {
      view.applyGrid(snapshot)
      let incremental = next.snapshot(snapshot)
      if snapshot["incremental"]?.bool == true && !incremental {
        cursor = Cursor()
        retry()
        return
      }
      let repeated = incremental && (next.sequence ?? Int.max) <= (cursor.sequence ?? -1)
      let history = repeated ? "" : snapshot["history"]?.string ?? ""
      if repeated { next = cursor }
      cursor = Cursor()
      try await parser.render(view.feedSender, text: history, reset: !incremental)
      try Task.checkCancellation()
      attached = true
      restart = false
      rename(snapshot)
      status = snapshot["status"]?.string ?? "unknown"
      pid = snapshot["pid"]?.int
      problem = snapshot["error"]?.string
      if let capacity = view.viewport?.capacity { resize(capacity) }
    } else {
      if type == "output" && !next.accepts(event) { return }
      switch type {
      case "output":
        if let data = event["data"]?.string {
          // Cancellation mid-chunk must force the next attachment to replace the partial screen.
          cursor = Cursor()
          try await parser.render(view.feedSender, text: data)
        }
      case "cleared":
        next = Cursor()
        cursor = Cursor()
        try await parser.render(view.feedSender, text: event["pendingControlSequence"]?.string ?? "", reset: true)
      case "activity":
        rename(event)
        view.applyGrid(event)
      case "exited":
        status = "exited"
        pid = nil
        view.programStatusProcessExited()
      case "error":
        status = "error"
        problem = event["message"]?.string
      case "closed": tabs?.remove(id)
      default: break
      }
    }
    try Task.checkCancellation()
    cursor = next
    // As in T3, a shell that has ended takes its terminal with it.
    if status == "exited" { tabs?.close(id) }
  }

  private func grid(_ size: TerminalDimensions) -> [String: JSON] {
    ["cols": .number(Double(min(1000, max(1, size.cols)))), "rows": .number(Double(min(500, max(1, size.rows))))]
  }

  func resize(_ size: TerminalDimensions) {
    sizing?.cancel()
    guard status == "running" else { return }
    sizing = Task {
      do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
      await call("resize", grid(size))
    }
  }

  func call(_ method: String, _ fields: [String: JSON] = [:]) async {
    guard let connection else { return }
    do {
      _ = try await connection.call("terminal." + method, .object(target.merging(fields) { _, new in new }))
    } catch {
      if !Task.isCancelled && self.connection === connection { problem = terminalFailure(error) }
    }
  }

  func write(_ text: String, binary: Bool = false, reply: Bool = false) {
    guard status == "running", let connection else { return }
    let previous = writer
    writer = Task { [pid, target] in
      await previous?.value
      guard self.connection === connection, self.pid == pid else { return }
      let chunks = await splitInput(text)
      for var chunk in chunks {
        if let pid { chunk["expectedPid"] = .number(Double(pid)) }
        if binary { chunk["binary"] = true }
        if reply { chunk["reply"] = true }
        do {
          _ = try await connection.call("terminal.write", .object(target.merging(chunk) { _, new in new }))
        } catch {
          if chunks.count > 1 {
            let bracketed = chunk["bracketedPaste"] != nil
            chunk[bracketed ? "bracketedPaste" : "plainWrite"] = "abort"
            chunk["data"] = bracketed ? "\u{1b}[201~" : ""
            _ = try? await connection.call("terminal.write", .object(target.merging(chunk) { _, new in new }))
          }
          if self.connection === connection { problem = terminalFailure(error) }
          return
        }
      }
    }
  }
}

/// What went wrong, in T3's words. A missing folder arrives as a tag and a path with no message.
func terminalFailure(_ error: Error) -> String {
  func folder(_ value: JSON) -> String? {
    if let tag = value["_tag"]?.string, let cwd = value["cwd"]?.string {
      switch tag {
      case "TerminalCwdNotFoundError": return "Terminal folder does not exist: \(cwd). Restore the folder at this path before retrying."
      case "TerminalCwdNotDirectoryError": return "Terminal cwd is not a directory: \(cwd)"
      case "TerminalCwdStatError": return "Failed to access terminal cwd: \(cwd)"
      default: break
      }
    }
    return (["error", "defect", "cause"].compactMap { value[$0] } + (value.array ?? [])).lazy.compactMap(folder).first
  }
  if case ConnectionError.rejected(let cause) = error, let text = folder(cause) { return text }
  return error.localizedDescription
}

@concurrent private func splitInput(_ text: String) async -> [[String: JSON]] { writes(text) }

// Let the stream acknowledge a batch only after the parser has consumed it.
private actor Parser {
  func render(_ sender: TerminalFeedSender, text: String, reset: Bool = false) throws {
    try Task.checkCancellation()
    if reset { sender.feed(text: "\u{1b}c\u{1b}[3J") }
    let bytes = Array(text.utf8)
    for offset in stride(from: 0, to: bytes.count, by: 4096) {
      try Task.checkCancellation()
      sender.feed(byteArray: bytes[offset..<min(offset + 4096, bytes.count)])
    }
  }
}
