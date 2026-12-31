import Foundation
import O2Core
import T3Kit

/// A comment on lines, as T3's `review-comment` record (packages/shared/src/reviewCommentFormat.ts).
struct ReviewComment: Equatable {
  static let kind = "review-comment"

  var sectionId: String
  var sectionTitle: String
  var filePath: String
  var startIndex: Int
  var endIndex: Int
  var rangeLabel: String
  var text: String
  var diff: String
  var fenceLanguage: String

  /// On lines of a file. `first` and `last` count from one.
  static func file(path: String, lines: [String], from first: Int, to last: Int, text: String) -> ReviewComment {
    let start = max(1, min(first, last))
    let end = max(start, max(first, last))
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let selected = start <= lines.count ? lines[(start - 1)..<min(end, lines.count)].joined(separator: "\n") : ""
    return ReviewComment(
      sectionId: "file:\(path)", sectionTitle: text.isEmpty ? "File excerpt" : "File comment", filePath: path,
      startIndex: start - 1, endIndex: end - 1, rangeLabel: start == end ? "L\(start)" : "L\(start) to L\(end)",
      text: text, diff: selected, fenceLanguage: fenceLanguage(path: path))
  }

  /// On lines of a diff. `indexes` are the first and last row in the file's diff.
  static func diff(path: String, sectionId: String, sectionTitle: String, lines: [PatchLine], indexes: ClosedRange<Int>, text: String) -> ReviewComment {
    ReviewComment(
      sectionId: sectionId, sectionTitle: sectionTitle, filePath: path, startIndex: indexes.lowerBound, endIndex: indexes.upperBound,
      rangeLabel: rangeLabel(lines), text: text.trimmingCharacters(in: .whitespacesAndNewlines), diff: excerpt(lines), fenceLanguage: "diff")
  }

  /// The selected rows as a unified diff, with a header for each unbroken run (packages/shared/src/diffExcerpt.ts).
  static func excerpt(_ lines: [PatchLine]) -> String {
    var runs: [[PatchLine]] = []
    for line in lines {
      if let previous = runs.last?.last, line.oldAt == previous.oldAt + (previous.old == nil ? 0 : 1),
        line.newAt == previous.newAt + (previous.new == nil ? 0 : 1)
      {
        runs[runs.count - 1].append(line)
      } else {
        runs.append([line])
      }
    }
    return runs.flatMap { run in
      // A side with no lines names the line before the change, as unified diffs do.
      let oldCount = run.count { $0.old != nil }
      let newCount = run.count { $0.new != nil }
      let oldStart = run[0].oldAt - (oldCount == 0 ? 1 : 0)
      let newStart = run[0].newAt - (newCount == 0 ? 1 : 0)
      return ["@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@"]
        + run.map { ($0.change == .add ? "+" : $0.change == .delete ? "-" : " ") + $0.text }
    }.joined(separator: "\n")
  }

  static func rangeLabel(_ lines: [PatchLine]) -> String {
    guard let first = lines.first, let last = lines.last, let start = first.new ?? first.old, let end = last.new ?? last.old, start <= end else {
      return lines.count == 1 ? "line" : "\(lines.count) lines"
    }
    let change = first.change
    let marker = change != .context && lines.allSatisfy { $0.change == change } ? (change == .add ? "+" : "-") : ""
    return start == end ? "\(marker)\(start)" : "\(marker)\(start) to \(marker)\(end)"
  }

  static func fenceLanguage(path: String) -> String {
    let name = String(path.split(separator: "/").last ?? "")
    var language = "text"
    if let dot = name.lastIndex(of: ".") {
      let rest = name[name.index(after: dot)...].lowercased()
      if !rest.isEmpty { language = rest }
    }
    return language.contains { $0.isWhitespace || $0 == "`" } || language.utf16.count > 64 ? "text" : language
  }

  /// The line the comment ends on, to show it there.
  var anchor: LineAnchor? {
    if sectionId.hasPrefix("file:") { return LineAnchor(path: filePath, isOld: false, line: endIndex + 1) }
    guard let last = Patch.parse("--- a/f\n+++ b/f\n" + diff).first?.lines.last else { return nil }
    return LineAnchor(path: filePath, isOld: last.change == .delete, line: last.change == .delete ? last.oldAt : last.newAt)
  }

  // MARK: As an attachment of the message

  /// Text longer than T3 takes is cut, with a note that it was.
  static func clamp(_ text: String, _ limit: Int) -> String {
    guard text.utf16.count > limit else { return text }
    let marker = "\n… truncated …"
    var units = Array(text.utf16.prefix(limit - marker.utf16.count))
    if let last = units.last, UTF16.isLeadSurrogate(last) { units.removeLast() }
    return String(decoding: units, as: UTF16.self) + marker
  }

  /// What the chip says: `app.ts L2`, with "(before)" for lines that were removed.
  var label: String {
    let name = filePath.split(separator: "/").last.map(String.init) ?? filePath
    var range = rangeLabel
    if let match = rangeLabel.wholeMatch(of: /([+-]?)(\d+)(?: to [+-]?(\d+))?/) {
      range = "L\(match.2)" + (match.3.map { " to L\($0)" } ?? "") + (match.1 == "-" ? " (before)" : "")
    }
    let clean = "\(name) \(range)".split { "[]\\".contains($0) || $0.isWhitespace }.joined(separator: " ")
    return String(clean.prefix(200))
  }

  /// `id` keeps an edited comment the same attachment.
  func context(id: String? = nil) -> DraftContext {
    DraftContext(
      id: id ?? "\(Self.kind)_\(UUID().uuidString.lowercased())", kind: Self.kind, label: label,
      fields: [
        "sectionId": .string(Self.clamp(sectionId, 255)),
        "sectionTitle": .string(Self.clamp(sectionTitle.isEmpty ? "Review" : sectionTitle, 2048)),
        "filePath": .string(Self.clamp(filePath, 2048)),
        "startIndex": .number(Double(startIndex)), "endIndex": .number(Double(endIndex)),
        "rangeLabel": .string(rangeLabel),
        "text": .string(Self.clamp(text, 16_000)),
        "diff": .string(Self.clamp(diff, 32_000)),
        "fenceLanguage": .string(fenceLanguage),
      ])
  }

  init(
    sectionId: String, sectionTitle: String, filePath: String, startIndex: Int, endIndex: Int, rangeLabel: String, text: String, diff: String,
    fenceLanguage: String
  ) {
    self.sectionId = sectionId
    self.sectionTitle = sectionTitle
    self.filePath = filePath
    self.startIndex = startIndex
    self.endIndex = endIndex
    self.rangeLabel = rangeLabel
    self.text = text
    self.diff = diff
    self.fenceLanguage = fenceLanguage
  }

  init?(_ context: DraftContext) {
    guard context.kind == Self.kind, let path = context.fields["filePath"]?.string, let section = context.fields["sectionId"]?.string else { return nil }
    self.init(
      sectionId: section, sectionTitle: context.fields["sectionTitle"]?.string ?? "", filePath: path,
      startIndex: context.fields["startIndex"]?.int ?? 0, endIndex: context.fields["endIndex"]?.int ?? 0,
      rangeLabel: context.fields["rangeLabel"]?.string ?? "", text: context.fields["text"]?.string ?? "",
      diff: context.fields["diff"]?.string ?? "", fenceLanguage: context.fields["fenceLanguage"]?.string ?? "text")
  }
}
