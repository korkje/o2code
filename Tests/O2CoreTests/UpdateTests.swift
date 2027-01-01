import Foundation
import T3Kit
import Testing

@testable import O2Core

struct UpdateTests {
  private func agent(
    _ driver: String, _ instance: String? = nil, status: String = "behind_latest", canUpdate: Bool = true, command: String = "npm install",
    checked: String = "1", more: JSON = [:]
  ) -> JSON {
    let json: JSON = [
      "driver": .string(driver), "instanceId": .string(instance ?? driver), "enabled": true, "checkedAt": .string(checked),
      "versionAdvisory": [
        "status": .string(status), "currentVersion": "1.0.0", "latestVersion": "1.1.0", "canUpdate": .bool(canUpdate), "updateCommand": .string(command),
      ],
    ]
    return json.patched(set: more, reset: nil)
  }

  @Test func offersEachAgentOnceThroughItsOwnAccount() {
    let found = AgentUpdate.list([agent("codex", "work", checked: "9"), agent("codex"), agent("claudeAgent"), agent("cursor", status: "current")])
    #expect(found.map(\.instance) == ["codex", "claudeAgent"])
    #expect(found.map(\.name) == ["Codex", "Claude"])
    #expect(AgentUpdate.list([agent("codex", "a", checked: "1"), agent("codex", "b", checked: "2")]).map(\.instance) == ["b"])
  }

  @Test func leavesOutWhatOneUpdateCannotDo() {
    #expect(AgentUpdate.list([agent("codex", canUpdate: false)]).isEmpty)
    #expect(AgentUpdate.list([agent("codex"), agent("codex", "work", canUpdate: false)]).isEmpty)
    #expect(AgentUpdate.list([agent("codex"), agent("codex", "work", command: "brew upgrade")]).isEmpty)
    #expect(AgentUpdate.list([agent("codex", more: ["enabled": false])]).isEmpty)
    #expect(AgentUpdate.list([agent("codex", more: ["compatibilityAdvisory": ["latestVersionStatus": "broken"]])]).isEmpty)
  }

  @Test func tellsHowTheLastUpdateWent() {
    let running = AgentUpdate.list([agent("codex", more: ["updateState": ["status": "running", "message": "Updating"]])])
    #expect(running.first?.isRunning == true && running.first?.problem == nil)
    let failed = AgentUpdate.list([agent("codex", more: ["updateState": ["status": "failed", "message": "No room"]])])
    #expect(failed.first?.isRunning == false && failed.first?.problem == "No room")
  }

  @Test func readsWhatGitHubHasThatIsNew() {
    let commits: JSON = [["sha": "a", "commit": ["message": "First\n\nMore"]], ["sha": "b", "commit": ["message": "Second"]]]
    #expect(AppUpdate.news(["status": "ahead", "ahead_by": 2, "commits": commits]) == .init(latest: "b", changes: ["Second", "First"], count: 2))
    #expect(AppUpdate.news(["status": "identical", "ahead_by": 0, "commits": []]) == nil)
    // This Mac has changes of its own, which an update would take away.
    #expect(AppUpdate.news(["status": "diverged", "ahead_by": 2, "commits": commits]) == nil)
  }

  @Test func readsWhichReleaseIsNewer() {
    func release(_ tag: String, _ files: [String] = ["O2-Code.dmg", "O2-Code.zip"]) -> JSON {
      ["tag_name": .string(tag), "body": "New here:\n\n- First\n* Second", "assets": .array(files.map { ["browser_download_url": .string("https://example.com/\($0)")] })]
    }
    #expect(
      AppUpdate.news(release("v0.10.0"), after: "0.9.1")
        == .init(latest: "0.10.0", changes: ["First", "Second"], count: 2, download: URL(string: "https://example.com/O2-Code.zip")))
    #expect(AppUpdate.news(release("v0.9.1"), after: "0.9.1") == nil && AppUpdate.news(release("v0.9.0"), after: "0.9.1") == nil)
    #expect(AppUpdate.news(release("v0.10.0", ["O2-Code.dmg"]), after: "0.9.1") == nil)
  }

  @Test func readsHowFarABuildIs() {
    #expect(AppUpdate.progress("[50/200] Compiling O2Core AppModel.swift") == 0.25 && AppUpdate.progress("[218 / 436] Workflows") == 0.5)
    #expect(AppUpdate.progress("Building for production...") == nil && AppUpdate.progress("[0/0]") == nil)
  }

  @Test func swapsWhatIsInTheAppAndKeepsTheOldOne() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? files.removeItem(at: folder) }
    func make(_ name: String, _ text: String) throws -> URL {
      let app = folder.appending(path: name)
      try files.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: app.appending(path: "Contents/what"))
      return app
    }
    func read(_ app: URL) -> String? { try? String(contentsOf: app.appending(path: "Contents/what"), encoding: .utf8) }
    let (app, new, previous) = (try make("app", "old"), try make("new", "new"), try make("previous", "older"))
    try AppUpdate.swap(new, into: app, keeping: previous)
    #expect(read(app) == "new" && read(previous) == "old" && read(new) == "new")
    #expect(try files.contentsOfDirectory(atPath: app.path) == ["Contents"])
    // Nothing to put in place leaves the app as it was.
    #expect(throws: (any Error).self) { try AppUpdate.swap(folder.appending(path: "missing"), into: app, keeping: previous) }
    #expect(read(app) == "new")
  }
}
