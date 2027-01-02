import Foundation

/// Everything the thread list needs: projects and thread summaries, kept current by
/// `orchestration.subscribeShell`.
public struct Shell: Sendable {
  public static let method = "orchestration.subscribeShell"
  public static let request: JSON = ["requestCompletionMarker": true]

  public private(set) var projects: [Project] = []
  public private(set) var threads: [String: ThreadSummary] = [:]
  public private(set) var isLoaded = false
  /// The folder of threads without a project, which the server's settings tell.
  public var scratchRoot: String? { didSet { if let scratchRoot, scratchRoot != oldValue { for index in projects.indices { projects[index].isHome(at: scratchRoot) } } } }
  private var sequence = -1.0

  private let serverId: String

  /// `serverId` marks every project and thread, for apps that show several servers together.
  public init(serverId: String = "") { self.serverId = serverId }

  private func project(_ json: JSON) -> Project? {
    var project = Project(json)
    project?.serverId = serverId
    if let scratchRoot { project?.isHome(at: scratchRoot) }
    return project
  }

  private func thread(_ json: JSON, archived: Bool = false) -> ThreadSummary? {
    var thread = ThreadSummary(json, archived: archived)
    thread?.serverId = serverId
    return thread
  }

  /// The threads as the sidebar shows them, with the requests of hidden subagents on their parents.
  public var listed: [ThreadSummary] { ThreadSummary.passUpRequests(threads) }

  public mutating func apply(_ item: JSON) {
    if item["kind"]?.string == "snapshot" {
      guard let snapshot = item["snapshot"] else { return }
      // With this key the snapshot only adds repository details to known projects; it has no threads.
      if isLoaded, item["resolvedRepositoryIdentityRoots"] != nil {
        for project in (snapshot["projects"]?.array ?? []).compactMap(project) where project.repository != nil {
          guard let index = projects.firstIndex(where: { $0.id == project.id && $0.path == project.path }) else { continue }
          projects[index].takeRepository(from: project)
        }
        return
      }
      projects = (snapshot["projects"]?.array ?? []).compactMap(project)
      let rows = (snapshot["threads"]?.array ?? []).compactMap { thread($0) }
        + (snapshot["archivedThreads"]?.array ?? []).compactMap { thread($0, archived: true) }
      threads = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
      sequence = snapshot["snapshotSequence"]?.number ?? 0
      isLoaded = true
      return
    }
    // A snapshot already contains every change up to its sequence, so replays are skipped.
    guard let next = item["sequence"]?.number, next > sequence else { return }
    sequence = next
    switch item["kind"]?.string {
    case "project.updated":
      guard var project = item["project"].flatMap(project) else { return }
      guard let index = projects.firstIndex(where: { $0.id == project.id }) else { return projects.append(project) }
      if project.repository == nil, projects[index].path == project.path { project.takeRepository(from: projects[index]) }
      projects[index] = project
    case "project.removed": projects.removeAll { $0.id == item["projectId"]?.string }
    case "thread.updated":
      if let thread = item["thread"].flatMap({ self.thread($0, archived: item["location"]?.string == "archive") }) { threads[thread.id] = thread }
    case "thread.removed": if let id = item["threadId"]?.string { threads[id] = nil }
    default: break
    }
  }
}
