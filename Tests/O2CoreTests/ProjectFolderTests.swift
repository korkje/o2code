import Foundation
import T3Kit
import Testing

@testable import O2Core
@testable import T3Kit

@MainActor struct ProjectFolderTests {
  private func project(_ id: String, on server: String = "a", repository: String? = nil) throws -> Project {
    var project = try #require(Project(["id": .string(id), "title": .string(id)]))
    (project.serverId, project.repository) = (server, repository)
    return project
  }

  private func thread(_ id: String, in project: String, on server: String = "a", minute: Int, _ more: [String: JSON] = [:]) throws -> ThreadSummary {
    let fields: [String: JSON] = ["id": .string(id), "projectId": .string(project), "status": "idle", "latestUserMessageAt": .string("2026-01-01T00:\(minute):00Z")]
    var thread = try #require(ThreadSummary(.object(fields.merging(more) { $1 })))
    thread.serverId = server
    return thread
  }

  @Test func sortsThreadsIntoTheirProjects() throws {
    let projects = [try project("notes", repository: "r"), try project("empty"), try project("shop"), try project("clone", on: "b", repository: "r")]
    let threads = [
      try thread("1", in: "shop", minute: 10), try thread("2", in: "notes", minute: 11), try thread("3", in: "clone", on: "b", minute: 12),
      try thread("4", in: "gone", minute: 13),
    ]
    let folders = ProjectFolder.sort(threads, projects: projects)
    // Clones on two machines share one, and a thread whose project is gone still has a place.
    #expect(folders.map { $0.threads.map(\.id) } == [["3", "2"], ["1"], ["4"]])
    #expect(folders.map { $0.project?.id } == ["notes", "shop", nil])
    #expect(ProjectFolder.sort([], projects: projects, kept: projects[1].ref).map { $0.project?.id } == ["empty"])
  }

  @Test func listsMatchingProjectsAsAsked() throws {
    func at(_ path: String, on server: String) throws -> Project {
      var project = try #require(Project(["id": .string(path), "title": "p", "workspaceRoot": .string(path), "repositoryIdentity": ["canonicalKey": "r", "rootPath": "/r"]]))
      project.serverId = server
      return project
    }
    let projects = [try at("/r", on: "a"), try at("/r/web", on: "a"), try at("/r/web", on: "b")]
    func count(_ grouping: Choices.ProjectGrouping) -> Int { Set(projects.map { $0.family(grouping) }).count }
    #expect(count(.repository) == 1)
    #expect(count(.folder) == 2)
    #expect(count(.separate) == 3)
  }

  @Test func showsAFewAndAlwaysTheOpenThread() throws {
    let threads = try (10..<19).map { try thread("\($0)", in: "p", minute: $0) }
    let folder = ProjectFolder.sort(threads, projects: [try project("p")])[0]
    let last = folder.threads[8].ref
    #expect(folder.shown(isOpen: true, showsAll: false, selected: nil).count == 6)
    #expect(folder.shown(isOpen: true, showsAll: false, selected: last).map(\.id).suffix(2) == ["13", "10"])
    #expect(folder.shown(isOpen: false, showsAll: true, selected: last).map(\.id) == ["10"])
    #expect(folder.shown(isOpen: true, showsAll: true, selected: last).count == 9)
  }
}
