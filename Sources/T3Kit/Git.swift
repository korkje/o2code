import Foundation

/// The state of a checkout, kept current by `subscribeVcsStatus`.
public struct GitStatus: Equatable, Sendable {
  public static let method = "subscribeVcsStatus"
  public static func request(folder: String) -> JSON { ["cwd": .string(folder), "omitWorkingTreeFiles": true] }

  public var branch: String?
  /// What the branch is compared with. Without one the counts cover uncommitted changes only.
  public var base: String?
  public var added = 0
  public var removed = 0

  /// `nil` when the event does not describe the checkout, or the folder is not a repository.
  public init?(event: JSON) {
    guard let local = event["local"], local["isRepo"]?.bool == true else { return nil }
    branch = local["refName"]?.string
    let changes = local["branchChanges"] ?? local["workingTree"]
    base = local["branchChanges"]?["baseRef"]?.string
    added = changes?["insertions"]?.int ?? 0
    removed = changes?["deletions"]?.int ?? 0
  }
}

/// A unified diff, split into files.
public struct Diff: Equatable, Sendable {
  public struct Line: Equatable, Sendable {
    public enum Kind: Sendable { case context, added, removed, hunk }
    public var kind: Kind
    public var text: String
  }

  public struct File: Equatable, Sendable {
    public var path: String
    public var lines: [Line] = []
    public var added: Int { lines.count { $0.kind == .added } }
    public var removed: Int { lines.count { $0.kind == .removed } }
  }

  public var files: [File] = []

  public init(_ patch: String) {
    var isInHunk = false
    // Lines are split by hand: a "\r\n" is one Character, and a file may contain other separators.
    for bytes in patch.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
      let line = String(Substring(bytes))
      if line.hasPrefix("diff --git ") {
        files.append(File(path: Self.path(line)))
        isInHunk = false
      } else if files.isEmpty {
        continue
      } else if line.hasPrefix("@@") {
        isInHunk = true
        files[files.count - 1].lines.append(Line(kind: .hunk, text: line))
      } else if isInHunk, let mark = line.first {
        let kind: Line.Kind? = switch mark {
        case "+": .added
        case "-": .removed
        case " ": .context
        default: nil
        }
        if let kind { files[files.count - 1].lines.append(Line(kind: kind, text: String(line.dropFirst()))) }
      } else if line.hasPrefix("+++ b/") || line.hasPrefix("rename to ") {
        files[files.count - 1].path = String(line.dropFirst(line.hasPrefix("+++") ? 6 : 10))
      }
    }
  }

  private static func path(_ header: String) -> String {
    header.range(of: " b/", options: .backwards).map { String(header[$0.upperBound...]) } ?? String(header.dropFirst(11))
  }
}

extension Connection {
  /// What the checkout in `folder` changed, against its base branch when it has one.
  public func branchDiff(folder: String) async throws -> Diff {
    let reply = try await call("review.getDiffPreview", ["cwd": .string(folder)])
    let sources = reply["sources"]?.array ?? []
    let source = sources.first { $0["kind"]?.string == "branch-range" } ?? sources.first
    return Diff(source?["diff"]?.string ?? "")
  }

  /// What one turn of a thread changed. Turns count from 1.
  public func turnDiff(threadId: String, turn: Int) async throws -> Diff {
    let reply = try await call(
      "orchestration.getTurnDiff",
      ["threadId": .string(threadId), "fromTurnCount": .number(Double(turn - 1)), "toTurnCount": .number(Double(turn))])
    let patches = [reply["diff"]?.string ?? ""] + (reply["repositories"]?.array ?? []).compactMap { $0["diff"]?.string }
    return Diff(patches.joined(separator: "\n"))
  }

  /// Opens a file or folder on the server's machine. `position` is left out for a plain folder.
  public func open(_ path: String, in editor: String, line: Int? = nil) async throws {
    let position: JSON = line.map { ["line": .number(Double($0))] } ?? .object([:])
    _ = try await call("shell.openInEditor", ["cwd": .string(path), "editor": .string(editor), "position": position])
  }
}
