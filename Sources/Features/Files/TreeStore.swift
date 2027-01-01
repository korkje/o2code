import Foundation
import Observation
import O2Core
import T3Kit

/// The project's folders as far as they were opened. What is unfolded is remembered.
@Observable final class TreeStore {
  struct Key: Hashable {
    var server: String
    var root: String
  }

  struct Row: Identifiable, Equatable {
    /// The folder or file, the last one of a chain of single folders.
    var path: String
    var name: String
    var depth: Int
    var isDirectory: Bool
    var isOpen: Bool
    var isIgnored: Bool
    var id: String { path }
  }

  private static var stores: [Key: TreeStore] = [:]

  static func store(_ key: Key) -> TreeStore {
    let store = stores[key] ?? TreeStore(key)
    stores[key] = store
    return store
  }

  let key: Key
  /// Listings by folder; "" is the project itself.
  private(set) var listed: [String: [WorkspaceEntry]] = [:]
  private(set) var expanded: Set<String>
  private(set) var isTruncated = false
  private(set) var problem: String?
  var selected: String?
  /// The last click, to tell a second one apart, and how far the tree is scrolled.
  @ObservationIgnored var lastClick: (path: String, time: Date)?
  @ObservationIgnored var scrollY: CGFloat?
  var filter = ""
  /// The matches of the filter, as a tree of their own. Nil while there is no filter.
  private(set) var found: [WorkspaceEntry]?

  private var storageKey: String { "filesExpanded \(key.server) \(key.root)" }

  private init(_ key: Key) {
    self.key = key
    expanded = []
    expanded = Set(UserDefaults.standard.stringArray(forKey: storageKey) ?? [])
  }

  private func remember() {
    if !AppModel.isStudio { UserDefaults.standard.set(Array(expanded), forKey: storageKey) }
  }

  // MARK: Reading

  func load(_ folder: String, _ connection: Connection?) async {
    guard let connection else { return }
    do {
      let result = try await connection.entries(root: key.root, directory: folder)
      if listed[folder] != result.entries { listed[folder] = result.entries }
      if result.truncated { isTruncated = true }
      problem = nil
      // A folder holding only a folder opens into it, so long chains take one click.
      if !folder.isEmpty, result.entries.count == 1, let only = result.entries.first, only.isDirectory, folder.split(separator: "/").count < 16 {
        expanded.insert(only.path)
        await load(only.path, connection)
      }
    } catch {
      if folder.isEmpty { problem = FileProblem.message(error) } else {
        expanded.remove(folder)
        listed[folder] = nil
      }
    }
  }

  /// Reads the project and every open folder again.
  func refresh(_ connection: Connection?) async {
    await load("", connection)
    for folder in expanded.sorted() { await load(folder, connection) }
    if !filter.isEmpty { await search(connection) }
  }

  func search(_ connection: Connection?) async {
    let query = filter.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else {
      found = nil
      return
    }
    guard let entries = try? await connection?.searchEntries(root: key.root, query: query), query == filter.trimmingCharacters(in: .whitespaces) else { return }
    found = entries
    selected = entries.first { !$0.isDirectory }?.path
  }

  // MARK: Folding

  func toggle(_ row: Row, _ connection: Connection?) {
    // The row of a chain stands for its first folder.
    if expanded.contains(row.path) {
      expanded.remove(row.path)
    } else {
      expanded.insert(row.path)
      Task { await load(row.path, connection) }
    }
    remember()
  }

  func expandAll(_ connection: Connection?) async {
    var queue = (listed[""] ?? []).filter { $0.isDirectory && !$0.isIgnored }.map(\.path)
    var count = 0
    while !queue.isEmpty, count < 200 {
      let folder = queue.removeFirst()
      count += 1
      expanded.insert(folder)
      if listed[folder] == nil { await load(folder, connection) }
      queue += (listed[folder] ?? []).filter { $0.isDirectory && !$0.isIgnored }.map(\.path)
    }
    remember()
  }

  func collapseAll() {
    expanded = []
    remember()
  }

  /// Unfolds down to a folder or file.
  func reveal(_ path: String, _ connection: Connection?) async {
    var folder = ""
    for part in path.split(separator: "/") {
      folder = folder.isEmpty ? String(part) : "\(folder)/\(part)"
      expanded.insert(folder)
      if listed[folder] == nil { await load(folder, connection) }
    }
    selected = path
    remember()
  }

  // MARK: Rows

  var rows: [Row] {
    if let found { return Self.rows(found: found) }
    return Self.rows(listed: listed, expanded: expanded)
  }

  /// Folders first, then by name with numbers in order.
  nonisolated static func order(_ a: WorkspaceEntry, _ b: WorkspaceEntry) -> Bool {
    a.isDirectory != b.isDirectory ? a.isDirectory : a.path.localizedStandardCompare(b.path) == .orderedAscending
  }

  static func rows(listed: [String: [WorkspaceEntry]], expanded: Set<String>) -> [Row] {
    var rows: [Row] = []
    func add(_ folder: String, depth: Int, ignored: Bool) {
      for entry in (listed[folder] ?? []).sorted(by: order) {
        var end = entry
        var name = entry.name
        while end.isDirectory, let children = listed[end.path], children.count == 1, children[0].isDirectory {
          end = children[0]
          name += "/" + end.name
        }
        let isIgnored = ignored || entry.isIgnored || end.isIgnored
        let isOpen = end.isDirectory && expanded.contains(entry.path) && expanded.contains(end.path)
        rows.append(Row(path: end.path, name: name, depth: depth, isDirectory: end.isDirectory, isOpen: isOpen, isIgnored: isIgnored))
        if isOpen { add(end.path, depth: depth + 1, ignored: isIgnored) }
      }
    }
    add("", depth: 0, ignored: false)
    return rows
  }

  /// Matches with the folders above them, all unfolded.
  static func rows(found: [WorkspaceEntry]) -> [Row] {
    var listed: [String: [WorkspaceEntry]] = [:]
    var known: Set<String> = []
    for entry in found {
      var path = ""
      let parts = entry.path.split(separator: "/")
      for (index, part) in parts.enumerated() {
        let parent = path
        path = path.isEmpty ? String(part) : "\(path)/\(part)"
        guard known.insert(path).inserted else { continue }
        listed[parent, default: []].append(WorkspaceEntry(path: path, isDirectory: index < parts.count - 1 || entry.isDirectory, isIgnored: index == parts.count - 1 && entry.isIgnored))
      }
    }
    return rows(listed: listed, expanded: known)
  }
}
