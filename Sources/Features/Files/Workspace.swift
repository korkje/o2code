import CryptoKit
import Foundation
import T3Kit

/// The calls about a project's files (packages/contracts/src/project.ts).
struct WorkspaceEntry: Equatable, Sendable {
  var path: String
  var isDirectory: Bool
  var isIgnored: Bool

  init(path: String, isDirectory: Bool, isIgnored: Bool = false) {
    self.path = path
    self.isDirectory = isDirectory
    self.isIgnored = isIgnored
  }

  init?(_ json: JSON) {
    guard let path = json["path"]?.string, !path.isEmpty else { return nil }
    self.init(path: path, isDirectory: json["kind"]?.string == "directory", isIgnored: json["ignored"]?.bool == true)
  }

  var name: String { path.split(separator: "/").last.map(String.init) ?? path }
}

struct FileContents: Sendable {
  var text: String
  var byteLength: Int
  var isTruncated: Bool
  var isReadOnly: Bool
}

/// One match of a search in contents. Ranges count UTF-16 units of the line.
struct ContentMatch: Equatable, Identifiable {
  var path: String
  var line: Int
  var text: String
  var ranges: [Range<Int>]
  var id: String { "\(path):\(line)" }

  init(path: String, line: Int, text: String, ranges: [Range<Int>]) {
    self.path = path
    self.line = line
    self.text = text
    self.ranges = ranges
  }

  init?(_ json: JSON) {
    guard let path = json["path"]?.string, let line = json["lineNumber"]?.int else { return nil }
    self.init(
      path: path, line: line, text: json["lineContent"]?.string ?? "",
      ranges: (json["matchRanges"]?.array ?? []).compactMap { range in
        guard let start = range["start"]?.int, let end = range["end"]?.int, start >= 0, end > start else { return nil }
        return start..<end
      })
  }
}

enum FileProblem {
  /// The reason T3 names when it refuses a file, such as `changed_on_disk`.
  static func failure(_ error: Error) -> String? {
    guard case ConnectionError.rejected(let cause) = error else { return nil }
    func find(_ json: JSON) -> String? {
      if let failure = json["failure"]?.string { return failure }
      for child in json.array ?? [] { if let found = find(child) { return found } }
      return json["error"].flatMap(find)
    }
    return find(cause)
  }

  /// T3's words for it (apps/web filePreviewMode).
  static func message(_ error: Error) -> String {
    switch failure(error) {
    case "path_not_file": "The path is a directory or special file, not a regular file."
    case "binary_file": "The file is binary and cannot be displayed as text."
    case "workspace_path_outside_root": "The requested path is outside the workspace."
    case "resolved_path_outside_root": "The path resolves to a location outside the workspace."
    case "operation_failed": "The file could not be accessed or read. It may be missing or inaccessible."
    case nil: error.localizedDescription
    default: "The workspace folder could not be accessed."
    }
  }
}

extension Connection {
  /// One folder's entries, or with no `directory` every file of the project.
  func entries(root: String, directory: String?) async throws -> (entries: [WorkspaceEntry], truncated: Bool) {
    var request: [String: JSON] = ["cwd": .string(root)]
    if let directory { request["directoryPath"] = .string(directory) }
    let reply = try await call("projects.listEntries", .object(request))
    return ((reply["entries"]?.array ?? []).compactMap(WorkspaceEntry.init), reply["truncated"]?.bool == true)
  }

  func searchEntries(root: String, query: String, limit: Int = 200) async throws -> [WorkspaceEntry] {
    let reply = try await call("projects.searchEntries", ["cwd": .string(root), "query": .string(String(query.prefix(256))), "limit": .number(Double(limit))])
    return (reply["entries"]?.array ?? []).compactMap(WorkspaceEntry.init)
  }

  func searchContents(root: String, query: String, caseSensitive: Bool, wholeWord: Bool, regex: Bool) async throws -> (
    matches: [ContentMatch], truncated: Bool, regexProblem: String?
  ) {
    let reply = try await call(
      "projects.searchContents",
      [
        "cwd": .string(root), "query": .string(query), "limit": 500, "caseSensitive": .bool(caseSensitive), "wholeWord": .bool(wholeWord),
        "useRegex": .bool(regex),
      ])
    return ((reply["matches"]?.array ?? []).compactMap(ContentMatch.init), reply["truncated"]?.bool == true, reply["regexFallbackError"]?.string)
  }

  /// `path` is relative to `root`, or absolute for a file elsewhere on the server's machine.
  func readFile(root: String, path: String, base64: Bool = false) async throws -> FileContents {
    var request: [String: JSON] = ["cwd": .string(root), "relativePath": .string(path)]
    if base64 { request["encoding"] = "base64" }
    let reply = try await call("projects.readFile", .object(request), limit: .seconds(60))
    return FileContents(
      text: reply["contents"]?.string ?? "", byteLength: reply["byteLength"]?.int ?? 0, isTruncated: reply["truncated"]?.bool == true,
      isReadOnly: reply["readOnly"]?.bool == true)
  }

  /// Writes only if the file still reads as one of `revisions`, when any are given.
  func writeFile(root: String, path: String, text: String, revisions: [String]?) async throws {
    var request: [String: JSON] = ["cwd": .string(root), "relativePath": .string(path), "contents": .string(text)]
    if let revisions { request["ifRevisions"] = .array(revisions.map(JSON.string)) }
    _ = try await call("projects.writeFile", .object(request), limit: .seconds(60))
  }
}

/// T3's name for a version of a file's text: its length as JavaScript counts it, and a hash.
nonisolated enum FileRevision {
  static func of(_ text: String) -> String {
    let hash = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    return "\(text.utf16.count):\(hash)"
  }
}
