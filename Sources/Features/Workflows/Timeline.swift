import Foundation
import T3Kit

// A run's steps told as the story of the run (packages/client-runtime/src/workflows.ts).

/// A step that took time or involved someone.
struct Beat: Equatable {
  /// A step's kind, or `run` for an invoked run.
  var kind: String
  var name: String
  var status: String
  var attempts: Int
  /// A failure's reason, or when a sleep wakes.
  var detail: String?
  var result: JSON
  /// What an agent said in closing, when its result is data.
  var said: String?
  /// For a step queued for a place in a pool, how many are ahead of it.
  var ahead: Int?
  var start: Date
  /// When it ended, or now while it is under way.
  var end: Date
  var threadId: String?
  var environmentId: String?
  var childRun: WorkflowRun?
  /// Another beat was under way at the same time.
  var parallel = false

  var isRunning: Bool { status == "running" }
  /// When it stops overlapping what starts after it: one still under way never does.
  fileprivate var openEnd: Date { isRunning ? .distantFuture : end }
}

enum FeedRow: Equatable {
  /// The quick steps between two beats.
  case quick([WorkflowStep])
  case beat(Beat)
  /// Steps that were under way at the same time.
  case together([Beat])

  var beats: [Beat] {
    switch self {
    case .quick: []
    case .beat(let beat): [beat]
    case .together(let beats): beats
    }
  }
}

enum Timeline {
  /// A step this short is bookkeeping between the parts of a run that take time.
  private static let quick = 1.0

  /// What took time or involved someone is a beat, and the quick steps between two beats fold into
  /// one row. An invoked run takes the place of the two steps that started and awaited it.
  static func rows(run: WorkflowRun, steps: [WorkflowStep], children: [WorkflowRun], now: Date) -> [FeedRow] {
    let childByStep = Dictionary(
      children.compactMap { child in child.parentRunId == run.id ? child.parentStep.map { ($0, child) } : nil }) { $1 }
    let started = JSON.parseDate(run.startedAt) ?? now
    // A caller's clock can be a minute old. Now is never before anything the run has done.
    let now = ([now, started] + steps.compactMap { JSON.parseDate($0.endedAt ?? $0.startedAt) }).max()!
    var rows: [FeedRow] = []
    var waiting: [WorkflowStep] = []
    func flush() {
      if !waiting.isEmpty { rows.append(.quick(waiting)) }
      waiting = []
    }
    for step in steps {
      // The step that started an invoked run is told by the wait that follows it.
      if step.kind == "step", step.name.hasSuffix("/start"), childByStep[String(step.name.dropLast(6))] != nil { continue }
      let start = JSON.parseDate(step.startedAt) ?? started
      let end = step.endedAt.flatMap(JSON.parseDate) ?? now
      let child = step.kind == "wait" ? childByStep[step.name] : nil
      // A place given at once is bookkeeping too; a wait for one is a beat.
      let isBeat =
        (step.kind != "step" && step.kind != "queue") || step.status != "completed" || step.attempts > 1
        || end.timeIntervalSince(start) >= quick
      guard isBeat else {
        waiting.append(step)
        continue
      }
      flush()
      rows.append(
        .beat(
          Beat(
            kind: child == nil ? step.kind : "run", name: step.name, status: step.status, attempts: step.attempts, detail: step.detail,
            result: step.result, said: step.said, ahead: step.ahead, start: start, end: max(start, end), threadId: step.threadId,
            environmentId: step.environmentId, childRun: child)))
    }
    flush()
    let beats = rows.flatMap(\.beats)
    return rows.map { row in
      guard case .beat(var beat) = row else { return row }
      beat.parallel = beats.contains { $0.name != beat.name && beat.start < $0.openEnd && $0.start < beat.openEnd }
      return .beat(beat)
    }
  }

  /// Beats that overlapped become one row, so two reviewers at once read as two at once.
  static func feed(_ rows: [FeedRow]) -> [FeedRow] {
    var feed: [FeedRow] = []
    var together: [Beat] = []
    var until = Date.distantPast
    func flush() {
      if together.count == 1 { feed.append(.beat(together[0])) } else if together.count > 1 { feed.append(.together(together)) }
      together = []
    }
    for row in rows {
      guard case .beat(let beat) = row else {
        flush()
        feed.append(row)
        continue
      }
      if !together.isEmpty, beat.parallel, beat.start < until {
        together.append(beat)
        until = max(until, beat.openEnd)
        continue
      }
      flush()
      together = [beat]
      until = beat.openEnd
    }
    flush()
    return feed
  }

  /// The step a paused run stopped at: the last that failed, unless the run went on after it.
  static func pausedBeat(_ feed: [FeedRow], status: RunStatus) -> Beat? {
    guard status == .paused else { return nil }
    let beats = feed.flatMap(\.beats)
    guard let failed = beats.last(where: { $0.status == "failed" }) else { return nil }
    let wentOn = feed.contains { row in
      switch row {
      case .quick(let steps): (steps.first.flatMap { JSON.parseDate($0.startedAt) } ?? .distantPast) >= failed.end
      default: row.beats.contains { $0.name != failed.name && $0.start >= failed.end }
      }
    }
    return wentOn ? nil : failed
  }

  /// Which part to open on: what waits on a person, then where it failed, then how it ended, then
  /// what is under way. `step:<name>`, `question:<name>`, `pause` or `end`.
  static func focus(_ feed: [FeedRow], status: RunStatus, ended: Bool, questions: [String]) -> String? {
    let beats = feed.flatMap(\.beats)
    if let asked = questions.first {
      let at = beats.first { $0.kind == "ask" && $0.isRunning && questions.contains($0.name) }
      return at.map { "step:\($0.name)" } ?? "question:\(asked)"
    }
    if status == .paused { return pausedBeat(feed, status: status).map { "step:\($0.name)" } ?? "pause" }
    if ended { return "end" }
    return (beats.last(where: \.isRunning) ?? beats.last).map { "step:\($0.name)" }
  }
}

/// What a person answered a question with, when a step's result is such an answer.
struct Answer: Equatable {
  var choice: String
  var reason: String?
  var answeredBy: String?
  var answeredBySession: String?
  var answeredAt: String?

  init?(_ result: JSON) {
    guard let choice = result["choice"]?.string else { return nil }
    self.choice = choice
    reason = QuestionView.text(result["reason"])
    answeredBy = QuestionView.text(result["answeredBy"])
    answeredBySession = QuestionView.text(result["answeredBySession"])
    answeredAt = QuestionView.text(result["answeredAt"])
  }

  /// "You said" for an answer from this Mac, otherwise who it was.
  func said(to session: String?) -> String {
    guard let answeredBy, answeredBySession == nil || answeredBySession != session else { return "You said" }
    return "\(answeredBy) said"
  }

  /// Who withdrew a question unanswered, and why.
  static func withdrawal(_ result: JSON) -> (by: String, reason: String?)? {
    let withdrawn = result["withdrawn"]
    return withdrawn?["by"]?.string.map { ($0, QuestionView.text(withdrawn?["reason"])) }
  }
}

/// An agent step's words, and the short facts of its result.
struct AgentSummary: Equatable {
  struct Fact: Equatable {
    var label: String
    var value: String
  }

  var said: String?
  var facts: [Fact] = []

  init(result: JSON, said: String?) {
    let kept = said?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if let text = result.string {
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      self.said = !kept.isEmpty ? kept : trimmed.isEmpty ? nil : trimmed
      return
    }
    guard let fields = result.object else {
      self.said = kept.isEmpty ? nil : kept
      return
    }
    let entries = fields.sorted { $0.key < $1.key }
    // With no closing words kept, the longest piece of prose in the result stands in for them.
    let prose = entries.compactMap { $0.value.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { $0.utf16.count >= 80 }.max { $0.utf16.count < $1.utf16.count }
    self.said = kept.isEmpty ? prose : kept
    facts = Array(entries.compactMap { key, value in Self.fact(value).map { Fact(label: Self.words(key), value: $0) } }.prefix(6))
  }

  private static func words(_ key: String) -> String {
    key.replacing(/([a-z0-9])([A-Z])/) { "\($0.output.1) \($0.output.2)" }.replacing(/[_\-]+/, with: " ").lowercased()
  }

  private static func fact(_ value: JSON) -> String? {
    switch value {
    case .bool(let flag): flag ? "yes" : "no"
    case .number: value.serialized()
    case .string(let text):
      Optional(text.trimmingCharacters(in: .whitespacesAndNewlines))
        .flatMap { $0.isEmpty || $0.utf16.count > 48 || $0.contains("\n") ? nil : $0 }
    case .array(let values) where !values.isEmpty && values.count <= 4:
      Optional(values.map(fact)).flatMap { parts in
        let joined = parts.compactMap(\.self).joined(separator: ", ")
        return parts.allSatisfy { $0 != nil } && joined.utf16.count <= 48 ? joined : nil
      }
    default: nil
    }
  }
}

/// Times and words T3 shows the same way everywhere.
enum Wording {
  /// The start of what an agent said, cut where a paragraph ends. Nil when all of it fits.
  static func saidStart(_ said: String, limit: Int) -> String? {
    let text = said.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    guard text.utf16.count > limit else { return nil }
    var paragraphs: [String] = []
    var fence: String?
    var separator = ""
    for (index, part) in split(text).enumerated() {
      if index % 2 == 1 {
        separator = part
        continue
      }
      // A blank line inside a fenced code block does not end a paragraph.
      if fence == nil { paragraphs.append(part) } else { paragraphs[paragraphs.count - 1] += separator + part }
      for line in part.components(separatedBy: "\n") {
        guard let match = line.wholeMatch(of: /[ ]{0,3}(`{3,}|~{3,})(.*)/) else { continue }
        let (marker, rest) = (String(match.output.1), match.output.2)
        if let open = fence {
          if marker.hasPrefix(open), rest.allSatisfy(\.isWhitespace) { fence = nil }
        } else if !(marker.first == "`" && rest.contains("`")) {
          fence = marker
        }
      }
    }
    var kept = paragraphs.first ?? ""
    for paragraph in paragraphs.dropFirst() {
      if kept.utf16.count + paragraph.utf16.count + 2 > limit { break }
      kept += "\n\n" + paragraph
    }
    // One paragraph that runs on is cut at a word, or between characters when there are no words.
    if kept.utf16.count > limit * 2 {
      var cut = ""
      for character in kept {
        if cut.utf16.count + String(character).utf16.count > limit { break }
        cut.append(character)
      }
      let next = kept.dropFirst(cut.count).first
      if next != " ", let space = cut.lastIndex(of: " "), space > cut.startIndex { cut = String(cut[..<space]) }
      kept = cut + "…"
    }
    return kept == text ? nil : kept
  }

  /// Paragraphs and the runs of blank lines between them, in turn.
  private static func split(_ text: String) -> [String] {
    var parts: [String] = []
    var start = text.startIndex
    for match in text.matches(of: /\n{2,}/) {
      parts.append(String(text[start..<match.range.lowerBound]))
      parts.append(String(text[match.range]))
      start = match.range.upperBound
    }
    parts.append(String(text[start...]))
    return parts
  }

  /// The first prose sentence of a reply, as one line of plain text.
  static func oneLine(_ text: String) -> String {
    var fence: String?
    var fenceDepth = 0
    var indented: String?
    var line: String?
    for candidate in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: CharacterSet(charactersIn: "\r\n")) {
      let quote = candidate.prefixMatch(of: /(?:[ ]{0,3}>[ \t]?)+/).map { String($0.output) } ?? ""
      let depth = quote.count { $0 == ">" }
      let content = String(candidate.dropFirst(quote.count))
      let marker = content.wholeMatch(of: /[ ]{0,3}(`{3,}|~{3,})(.*)/).map { (String($0.output.1), String($0.output.2)) }
      if depth < fenceDepth { fence = nil }
      if let open = fence {
        if depth == fenceDepth, let marker, marker.0.hasPrefix(open), marker.1.allSatisfy(\.isWhitespace) { fence = nil }
        continue
      }
      if let marker, !(marker.0.first == "`" && marker.1.contains("`")) {
        (fence, fenceDepth) = (marker.0, depth)
        continue
      }
      if content.allSatisfy(\.isWhitespace) || content.prefixMatch(of: /[ ]{0,3}#{1,6}(?:[ \t]|$)/) != nil
        || candidate.prefixMatch(of: /[ \t]*\|/) != nil
      { continue }
      if content.prefixMatch(of: /(?:[ ]{4}|[ ]{0,3}\t)/) == nil {
        line = candidate
        break
      }
      if indented == nil { indented = candidate }
    }
    var plain = (line ?? indented ?? "").trimmingCharacters(in: .whitespaces)
    plain = replaced(plain, #"^(?:>\s*)+"#, "")
    plain = replaced(plain, #"^([-*]|\d+\.)\s+"#, "")
    // Code keeps its text, so it stands aside while marks and sentence ends are looked for.
    var code: [String] = []
    while let match = plain.firstMatch(of: /(`+)(.+?)\1(?!`)/) {
      code.append(String(match.output.2))
      plain.replaceSubrange(match.range, with: "\u{0}\(code.count - 1)\u{0}")
    }
    plain = withoutLinks(plain)
    plain = replaced(plain, #"(?<![\p{L}\p{M}\p{N}_/])(__|_)(\S(?:.*?\S)?)\1(?![\p{L}\p{M}\p{N}_/])"#, "$2")
    // A glob star is not an emphasis mark: `src/**/*.ts` and `*.ts` stay as written.
    plain = replaced(plain, #"(?<![/\\*])(?!\*\.[\p{L}\p{N}_{*])(\*{1,3})(?![*/])(\S(?:.*?\S)??)(?<![/\\*])\1(?!\*)"#, "$2")
    // CJK sentences end in full-width marks with no space after them.
    if let end = plain.range(of: #"(?<!(?:^|\s)["'“‘])[.!?]["'”’]?(?=\s|$)|[。！？]["'”’）」』]?"#, options: .regularExpression) {
      plain = String(plain[..<end.upperBound])
    }
    for (index, inner) in code.enumerated() { plain = plain.replacingOccurrences(of: "\u{0}\(index)\u{0}", with: inner) }
    return plain
  }

  private static func replaced(_ text: String, _ pattern: String, _ template: String) -> String {
    text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
  }

  /// `[label](address)` and `![alt](address)` read as their label.
  private static func withoutLinks(_ text: String) -> String {
    let characters = Array(text)
    var openers: [Int] = []
    var labels: [Int: Int] = [:]  // opening bracket to closing bracket
    var ends: [Int: Int] = [:]  // closing bracket to the end of the address
    var index = 0
    while index < characters.count {
      switch characters[index] {
      case "\\": index += 1
      case "[": openers.append(index)
      case "]":
        if let open = openers.popLast(), let end = addressEnd(characters, from: index + 1) {
          labels[open] = index
          ends[index] = end
          index = end
          continue
        }
      default: break
      }
      index += 1
    }
    var out = ""
    index = 0
    while index < characters.count {
      if labels[index] != nil {
        if out.last == "!" { out.removeLast() }
        index += 1
      } else if let end = ends[index] {
        index = end
      } else {
        out.append(characters[index])
        index += 1
      }
    }
    return out
  }

  /// Past the `)` that closes the address starting at `from`, which may hold parentheses of its own.
  private static func addressEnd(_ characters: [Character], from: Int) -> Int? {
    guard from < characters.count, characters[from] == "(" else { return nil }
    var depth = 0
    var index = from
    var angled = false
    while index < characters.count {
      switch characters[index] {
      case "<": angled = true
      case ">": angled = false
      case "(" where !angled: depth += 1
      case ")" where !angled:
        depth -= 1
        if depth == 0 { return index + 1 }
      default: break
      }
      index += 1
    }
    return nil
  }

  /// T3's formatDuration.
  static func duration(_ seconds: TimeInterval) -> String {
    let ms = max(seconds, 0) * 1000
    if ms < 1000 { return "\(seconds < 0 ? 0 : max(1, Int(ms.rounded())))ms" }
    if ms < 10_000 {
      let tenths = (ms / 100).rounded() / 10
      return tenths == tenths.rounded() ? "\(Int(tenths))s" : "\(tenths)s"
    }
    let total = Int((ms / 1000).rounded())
    if total < 60 { return "\(total)s" }
    let (hours, minutes, rest) = (total / 3600, total % 3600 / 60, total % 60)
    if hours == 0 { return "\(minutes)m \(rest)s" }
    if minutes > 0 { return "\(hours)h \(minutes)m \(rest)s" }
    return rest > 0 ? "\(hours)h \(rest)s" : "\(hours)h"
  }

  /// A step's time in one shape down a column: 0.3s, 9.7s, 12s, then minutes.
  static func stepTime(_ seconds: TimeInterval) -> String {
    let ms = seconds * 1000
    if ms < 9950, ms.truncatingRemainder(dividingBy: 1000) != 0 {
      return String(format: "%.1fs", max(ms, 100) / 1000)
    }
    let total = Int((ms / 1000).rounded())
    return total < 60 ? "\(total)s" : duration(seconds)
  }

  /// "just now", "5m ago", "3h ago" or "2d ago".
  static func ago(_ date: Date, now: Date = .now) -> String {
    let seconds = now.timeIntervalSince(date)
    if seconds < 60 { return "just now" }
    if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
    if seconds < 86_400 { return "\(Int(seconds / 3600))h ago" }
    return "\(Int(seconds / 86_400))d ago"
  }

  static func ago(_ text: String?, now: Date = .now) -> String {
    text.flatMap(JSON.parseDate).map { ago($0, now: now) } ?? ""
  }
}
