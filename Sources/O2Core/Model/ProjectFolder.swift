import Foundation
import T3Kit

extension Project {
  /// The same for projects that are listed as one.
  package func family(_ grouping: Choices.ProjectGrouping) -> String {
    let own = "\(serverId)/\(id)"
    guard grouping != .separate, let repository else { return own }
    guard grouping == .folder, let root = repositoryRoot, path.hasPrefix(root + "/") else { return repository }
    return "\(repository)::\(path.dropFirst(root.count + 1))"
  }
}

/// The active threads of one project, for a sidebar grouped by project. Clones of a repository
/// share a folder.
package struct ProjectFolder: Identifiable, Equatable, Sendable {
  package enum Dot: Sendable { case attention, failed, working, unread }

  /// How many threads an open folder shows before it is asked for the rest.
  package static let preview = 6

  package let id: String
  /// The one its name, icon and new threads come from. Missing when the server no longer has it.
  package let project: Project?
  package private(set) var threads: [ThreadSummary] = []

  /// Folders in the order of the projects, newest thread first. Those without threads are left out,
  /// except `kept`: a project that was asked for should be there to start a thread in.
  package static func sort(_ threads: [ThreadSummary], projects: [Project], by grouping: Choices.ProjectGrouping = .repository, kept: Ref? = nil) -> [ProjectFolder] {
    var folders: [ProjectFolder] = []
    var places: [Ref: Int] = [:]
    for project in projects {
      let id = project.family(grouping)
      if let place = folders.firstIndex(where: { $0.id == id }) {
        places[project.ref] = place
      } else {
        places[project.ref] = folders.count
        folders.append(ProjectFolder(id: id, project: project))
      }
    }
    for thread in threads.sorted(by: { ($1.lastMessageAt, $0.id) < ($0.lastMessageAt, $1.id) }) {
      if places[thread.projectRef] == nil {
        places[thread.projectRef] = folders.count
        folders.append(ProjectFolder(id: "\(thread.serverId)/\(thread.projectId)", project: nil))
      }
      folders[places[thread.projectRef]!].threads.append(thread)
    }
    let keptPlace = kept.flatMap { places[$0] }
    return folders.enumerated().filter { !$1.threads.isEmpty || $0 == keptPlace }.map(\.element)
  }

  /// What it lists: none when closed, the first few when open, and always the thread that is open.
  package func shown(isOpen: Bool, showsAll: Bool, selected: Ref?) -> [ThreadSummary] {
    let limit = !isOpen ? 0 : showsAll ? threads.count : Self.preview
    return threads.prefix(limit) + threads.dropFirst(limit).filter { $0.ref == selected }
  }

  /// The most urgent thing among threads that are out of sight.
  package static func dot(for hidden: some Sequence<ThreadSummary>) -> Dot? {
    var dot: Dot?
    for thread in hidden {
      switch thread.status {
      case .approval, .question, .plan, .limited: return .attention
      case .failed: dot = .failed
      case .working, .waiting: if dot != .failed { dot = .working }
      case .ready: if thread.isUnread, dot == nil { dot = .unread }
      }
    }
    return dot
  }
}
