import Foundation
import O2Core
import Observation
import T3Kit

/// What the app's project list leaves out: pins, actions and extra folders, kept current.
@Observable final class ProjectData {
  private(set) var projects: [String: JSON] = [:]

  func follow(_ server: Server) async {
    guard let connection = server.connection else { return }
    try? await connection.stream(Shell.method, Shell.request) { items in
      for item in items { apply(item) }
    }
  }

  func apply(_ item: JSON) {
    if let list = item["snapshot"]?["projects"]?.array {
      // A later snapshot without threads only adds repository details to what is known.
      if !projects.isEmpty, item["resolvedRepositoryIdentityRoots"] != nil { return }
      projects = Dictionary(list.compactMap { project in project["id"]?.string.map { ($0, project) } }, uniquingKeysWith: { $1 })
    } else if item["kind"]?.string == "project.updated", let project = item["project"], let id = project["id"]?.string {
      projects[id] = project
    } else if item["kind"]?.string == "project.removed", let id = item["projectId"]?.string {
      projects[id] = nil
    }
  }
}

/// The changes to a project itself, as T3 sends them.
enum ProjectChange {
  static func update(_ project: String, _ fields: [String: JSON]) -> JSON {
    mutation("project.update", project, fields)
  }

  /// Threads go with it. The server refuses when one appeared after these were counted.
  static func delete(_ project: String, threads: [String]) -> JSON {
    mutation("project.delete", project, ["force": true, "expectedThreadIds": .array(threads.map(JSON.string))])
  }

  private static func mutation(_ type: String, _ project: String, _ fields: [String: JSON]) -> JSON {
    var mutation = fields
    mutation["type"] = .string(type)
    mutation["commandId"] = .string(UUID().uuidString.lowercased())
    mutation["projectId"] = .string(project)
    return .object(mutation)
  }
}
