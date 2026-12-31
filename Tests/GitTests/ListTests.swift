import Foundation
import T3Kit
import Testing

@testable import Git

/// Cases from T3's BranchToolbar.logic.test.ts, projectScripts.test.ts and threadRepositories.test.ts.

@Suite struct BranchTests {
  @Test func reusesAnotherWorktreeThatHasTheBranch() {
    let first = BranchTarget(
      Branch(name: "main", isDefault: true, worktree: "/repo"), project: "/repo/nested-checkout/packages/app",
      root: "/repo/nested-checkout", worktree: nil)
    #expect(first == BranchTarget(folder: "/repo", worktree: "/repo", reusesWorktree: true, staysInCheckout: false))
    let second = BranchTarget(
      Branch(name: "b", worktree: "/repo/.t3/worktrees/feature-b"), project: "/repo", root: nil, worktree: "/repo/.t3/worktrees/feature-a")
    #expect(second == BranchTarget(
      folder: "/repo/.t3/worktrees/feature-b", worktree: "/repo/.t3/worktrees/feature-b", reusesWorktree: true, staysInCheckout: false))
  }

  @Test(arguments: [
    ("/repo", "/repo/.t3/worktrees/feature-a", "/repo"), ("/repo/packages/app", "/repo/.t3/worktrees/feature-a", "/repo"),
    ("/repo/packages/app", nil, "/repo"), ("/repo/packages/app", "/repo/.t3/worktrees/feature-a", nil), ("/repo/packages/app", nil, nil),
  ] as [(String, String?, String?)])
  func returnsToTheProjectFolderWhenTheBranchLivesThere(project: String, worktree: String?, root: String?) {
    let target = BranchTarget(Branch(name: "main", isDefault: true, worktree: "/repo"), project: project, root: root, worktree: worktree)
    #expect(target == BranchTarget(folder: "/repo", worktree: nil, reusesWorktree: true, staysInCheckout: worktree == nil))
  }

  @Test func staysInTheWorktreeForOtherBranches() {
    let target = BranchTarget(Branch(name: "x"), project: "/repo", root: nil, worktree: "/repo/.t3/worktrees/feature-a")
    #expect(target == BranchTarget(
      folder: "/repo/.t3/worktrees/feature-a", worktree: "/repo/.t3/worktrees/feature-a", reusesWorktree: false, staysInCheckout: true))
  }

  @Test func leavesAWorktreeForTheDefaultBranch() {
    let target = BranchTarget(Branch(name: "main", isDefault: true), project: "/repo", root: nil, worktree: "/wt/a")
    #expect(target == BranchTarget(folder: "/repo", worktree: nil, reusesWorktree: false, staysInCheckout: false))
  }

  @Test(arguments: [
    ("/repo/wt-a", nil, true, true), ("/repo/wt-a", "/repo/wt-b", true, true), ("/repo/wt-a", "/repo/wt-a", true, false),
    ("/repo/wt-a", nil, false, false),
  ] as [(String, String?, Bool, Bool)])
  func aRunningTurnKeepsItsFolder(current: String, next: String?, running: Bool, blocked: Bool) {
    #expect(BranchTarget.isBlocked(current: current, next: next, isRunning: running) == blocked)
  }

  @Test func trustsAWorktreeOnlyWhenItStillHasTheBranch() {
    let listed = Branch(name: "previous", worktree: "/worktree-b")
    var current = listed
    current.isCurrent = true
    var elsewhere = listed
    elsewhere.worktree = nil
    #expect(BranchTarget.confirmed(listed, [current]).worktree == "/worktree-b")
    #expect(BranchTarget.confirmed(listed, [elsewhere]).worktree == nil)
    #expect(BranchTarget.confirmed(listed, [listed]).worktree == "/worktree-b")
    #expect(BranchTarget.confirmed(listed, nil).worktree == nil)
  }

  @Test func hidesOriginBranchesThatHaveALocalOne() {
    let remote = Branch(name: "origin/feature/demo", isRemote: true, remoteName: "origin")
    let only = Branch(name: "origin/feature/remote-only", isRemote: true, remoteName: "origin")
    #expect(Branch.withoutShadowed([Branch(name: "feature/demo"), remote, only]) == [Branch(name: "feature/demo"), only])
    let other = Branch(name: "feature/demo", isRemote: false)
    #expect(Branch.withoutShadowed([other, only]) == [other, only])
  }

  @Test func namesBranches() {
    #expect(Branch.newName("new   branch") == "new-branch")
    #expect(Branch.newName("  padded  ") == "padded")
    #expect(Branch(name: "my/fork/feature", isRemote: true, remoteName: "my/fork").localName == "feature")
    #expect(Branch(name: "origin/feature/x", isRemote: true).localName == "feature/x")
    #expect(Branch(name: "feature/x").localName == "feature/x")
  }

  @Test func mergesPagesAndKeepsTheLocalBranch() {
    let remote = Branch(name: "a", isRemote: true)
    #expect(Branch.merged([[remote, Branch(name: "b")], [Branch(name: "a")]]) == [Branch(name: "a"), Branch(name: "b")])
    #expect(Branch.merged([[Branch(name: "a")], [remote]]) == [Branch(name: "a")])
  }

  @Test func noticesAThreadOnAnotherBranch() {
    let found = BranchMismatch.find(isWorktreeMode: false, worktree: nil, thread: "feature/thread", current: "feature/current")
    #expect(found?.thread == "feature/thread")
    #expect(BranchMismatch.find(isWorktreeMode: false, worktree: "/wt", thread: "a", current: "b") == nil)
  }
}

@Suite struct ScriptTests {
  private func script(_ id: String, setup: Bool = false, settle: Bool = false) -> Script {
    var script = Script(id: id, name: id.capitalized, command: "true")
    (script.runOnWorktreeCreate, script.runOnSettle) = (setup, settle)
    return script
  }

  @Test func omitsTheShortcutForIdsTooLongForOne() {
    #expect(Script.command(for: "install-javascript-dependencies") == nil)
    #expect(Script.command(for: "lint") == "script.lint.run")
    #expect(Script.command(for: "test") == "script.test.run")
  }

  @Test func makesIdsFromNames() {
    #expect(Script.nextId("Run Tests", taken: []) == "run-tests")
    #expect(Script.nextId("Run Tests", taken: ["run-tests"]) == "run-tests-2")
    #expect(Script.nextId("!!!", taken: []) == "script")
    let long = String(repeating: "a", count: 40)
    #expect(Script.nextId(long, taken: [String(repeating: "a", count: 24)]).count == 24)
  }

  @Test func movesSetupAndSettleToTheScriptThatClaimsThem() {
    let holder = script("holder", setup: true, settle: true)
    let settleTaken = holder.releasing(for: script("next", settle: true))
    #expect(settleTaken.runOnWorktreeCreate && !settleTaken.runOnSettle)
    let setupTaken = holder.releasing(for: script("next", setup: true))
    #expect(!setupTaken.runOnWorktreeCreate && setupTaken.runOnSettle)
    #expect(holder.releasing(for: script("next")) == holder)
  }

  @Test func picksTheMainScript() {
    #expect(Script.primary([script("setup", setup: true), script("test")])?.id == "test")
    #expect(Script.primary([script("setup", setup: true)])?.id == "setup")
    #expect(Script.primary([script("bye", settle: true)]) == nil)
    #expect(script("a", setup: true, settle: true).menuName == "A (setup, on settle)")
  }

  @Test func resolvesWhichListAProjectUses() throws {
    let legacy = [script("legacy")]
    func ids(_ settings: String) throws -> [String] {
      Script.resolve(settings: try JSON.parse(settings), projectId: "p", projectScripts: legacy).map(\.id)
    }
    let shared = #""defaultProjectScripts":[{"id":"shared","name":"S","command":"s"}]"#
    #expect(try ids("{\(shared)}") == ["legacy"])
    #expect(try ids("{\(shared),\"projectSettingsFolded\":true}") == ["shared"])
    #expect(try ids("{\(shared),\"projectScriptOverrides\":{\"p\":null}}") == ["shared"])
    #expect(try ids("{\(shared),\"projectSettingsOverrides\":{\"p\":{\"defaultProjectScripts\":[]}}}") == [])
  }

  @Test func keepsWhatItDoesNotKnowWhenSaving() throws {
    let json = try JSON.parse(
      #"{"id":"a","name":"A","command":"c","icon":"build","runOnWorktreeCreate":true,"async":false,"later":{"x":1}}"#)
    let script = try #require(Script(json))
    #expect(script.waitsForSetup)
    #expect(script.json == json)
    #expect(Script(id: "b", name: "B", command: "c").json["async"] == nil)
  }

  @Test func typesTheCommandAsEnterWould() {
    #expect(Script.terminalInput("a\nb\r\nc") == " a\rb\rc\r")
    #expect(Script.environment(project: "/p", worktree: nil) == ["T3CODE_PROJECT_ROOT": "/p"])
    #expect(Script.environment(project: "/p", worktree: "/w")["T3CODE_WORKTREE_PATH"] == "/w")
  }

  @Test func readsT3JSONWithCommentsAndTrailingCommas() {
    let file = ProjectFile.scripts(
      """
      // Shared scripts
      {
        "scripts": [
          { "name": " Dev ", "command": "bun dev // not a comment", "previewUrl": "http://localhost:5173", "autoOpenPreview": true, },
          /* setup */ { "name": "Setup", "command": "bun i", "icon": "configure", "runOnWorktreeCreate": true, "async": false },
        ],
      }
      """)
    #expect(file.map(\.name) == ["Dev", "Setup"])
    #expect(file.first?.command == "bun dev // not a comment")
    #expect(file.first?.opensPreview == true)
    #expect(file.last?.waitsForSetup == true)
    #expect(ProjectFile.scripts("{\"scripts\":[{\"name\":\"\",\"command\":\"x\"}]}").isEmpty)
    #expect(ProjectFile.importable(file, into: [Script(id: "x", name: "dev", command: "other")]).map(\.name) == ["Setup"])
    #expect(ProjectFile.importable(file, into: [Script(id: "x", name: "Install", command: "bun i")]).map(\.name) == ["Dev"])
  }

  @Test func numbersTerminals() {
    #expect(Terminal.nextId(["term-1", "term-3", "other"]) == "term-2")
    #expect(Terminal.idle([["terminalId": "term-2", "hasRunningSubprocess": false], ["terminalId": "term-1", "hasRunningSubprocess": true]]) == "term-2")
    #expect(Terminal.idle([["terminalId": "setup-abc"]]) == nil)
  }

  @Test func readsShortcuts() throws {
    let keys = try #require(Keys(try JSON.parse(#"{"key":"k","modKey":true,"shiftKey":true}"#)))
    #expect(keys.value == "mod+shift+k")
    #expect(keys.label == "⇧⌘K")
  }
}

@Suite struct RepositoryTests {
  private func projection() throws -> JSON {
    func scope(_ id: String, _ cwd: String, _ label: String?) -> String {
      let repository = label.map { ",\"repositoryPath\":\"\(cwd)\",\"label\":\"\($0)\"" } ?? ""
      return "{\"id\":\"\(id)\",\"cwd\":\"\(cwd)\"\(repository)}"
    }
    func checkpoint(_ scope: String, _ ordinal: Int, run: Bool = true) -> String {
      "{\"scopeId\":\"\(scope)\",\"ordinalWithinScope\":\(ordinal),\"runId\":\(run ? "\"r\(ordinal)\"" : "null")}"
    }
    let scopes = [
      scope("scope-root", "/work/wrapper", nil), scope("scope-web", "/work/wrapper/web", "web"),
      scope("scope-api", "/work/wrapper/services/api", "api"), scope("scope-shared", "/work/shared", "api"),
    ]
    let checkpoints = [
      checkpoint("scope-api", 0, run: false), checkpoint("scope-api", 1), checkpoint("scope-web", 1), checkpoint("scope-shared", 1, run: false),
      checkpoint("scope-shared", 2),
    ]
    return try JSON.parse("{\"checkpointScopes\":[\(scopes.joined(separator: ","))],\"checkpoints\":[\(checkpoints.joined(separator: ","))]}")
  }

  private func repository(_ path: String, cwd: String? = nil) -> TrackedRepository {
    TrackedRepository(path: path, name: URL(filePath: path).lastPathComponent, cwd: cwd ?? path)
  }

  @Test func ordersChangedRepositoriesByLatestChange() throws {
    #expect(Repositories.changed(try projection()).map(\.path) == ["/work/shared", "/work/wrapper/services/api", "/work/wrapper/web"])
  }

  @Test func putsPinsFirstAndDropsTheThreadsOwnFolder() throws {
    let changed = Repositories.changed(try projection())
    let pinned = ["/work/wrapper/docs", "/work/wrapper/web", "/work/wrapper"].map { repository($0) }
    let sections = Repositories.sections(
      changed: changed, pinned: pinned, threadCwd: "/work/wrapper", taskFolder: nil, reachesTracked: true)
    #expect(sections.map(\.path) == ["/work/wrapper/docs", "/work/wrapper/web", "/work/shared", "/work/wrapper/services/api"])
    #expect(sections.map(\.origin) == [.pinned, .pinned, .changed, .changed])
    let unreached = Repositories.sections(
      changed: changed, pinned: pinned, threadCwd: "/work/wrapper", taskFolder: nil, reachesTracked: false)
    #expect(unreached.map(\.origin) == [.changed, .changed, .changed])
  }

  @Test func listsATaskFoldersWorktreesAndNeverASharedCheckout() throws {
    let folder = TaskFolder(
      root: "/wt/task", projectRoot: "/work/wrapper",
      repositories: [
        repository("/work/wrapper/docs", cwd: "/wt/task/docs"), repository("/work/wrapper/web", cwd: "/wt/task/web"),
        repository("/work/wrapper/services/api", cwd: "/wt/task/services/api"),
      ])
    let changed = Repositories.changed(try projection()) + [repository("/work/wrapper/web/vendor/lib", cwd: "/wt/task/web/vendor/lib")]
    let sections = Repositories.sections(
      changed: changed, pinned: [repository("/work/wrapper/cli")], threadCwd: "/wt/task", taskFolder: folder, reachesTracked: true)
    #expect(sections.map(\.cwd) == ["/wt/task/services/api", "/wt/task/web", "/wt/task/docs", "/wt/task/web/vendor/lib"])
    #expect(sections.map(\.origin) == [.worktree, .worktree, .worktree, .changed])
    let folders = try JSON.parse(
      #"{"folders":[{"path":"/work/wrapper","name":"wrapper","state":"git"},{"path":"/work/wrapper/docs","name":"docs","state":"git"},{"path":"/work/wrapper/notes","name":"notes","state":"plain"},{"path":"/work/shared","name":"shared","state":"git"}]}"#)
    #expect(Repositories.addable(folders, taskFolder: folder).map(\.path) == ["/work/shared"])
    #expect(Repositories.pinnable(folders, sections: sections, threadCwd: "/work/wrapper").map(\.path) == ["/work/shared"])
  }
}

@Suite struct SetupTests {
  @Test func showsOnlyWhileItHasSomethingToSay() throws {
    func setup(_ phase: String, _ stages: String = "[]") throws -> WorktreeSetup {
      try #require(WorktreeSetup(try JSON.parse("{\"phase\":\"\(phase)\",\"endedAt\":\"2026-01-01T10:00:00.000Z\",\"stages\":\(stages)}")))
    }
    let later = JSON.parseDate("2026-01-01T11:00:00.000Z")
    #expect(try setup("running").isVisible(followUp: later, agentStarted: true))
    #expect(try setup("done").isVisible(followUp: nil, agentStarted: false))
    #expect(try !setup("done").isVisible(followUp: nil, agentStarted: true))
    #expect(try setup("done", #"[{"id":"setup-script","status":"failed"}]"#).isVisible(followUp: nil, agentStarted: true))
    #expect(try !setup("failed").isVisible(followUp: later, agentStarted: true))
    #expect(try setup("done", #"[{"id":"setup-script","status":"failed"}]"#).title == "Worktree ready, setup script failed")
    #expect(try !setup("running", #"[{"id":"check-project","status":"running"}]"#).canCancel)
  }

  @Test func findsThePreparationThatCanBeRunAgain() throws {
    let projection = try JSON.parse(
      """
      {"runs":[{"id":"a","status":"failed","workspacePreparation":{"type":"worktree"}},
        {"id":"b","status":"interrupted","startedAt":null,"workspacePreparation":{"type":"worktree"}},
        {"id":"c","status":"failed"}],
      "turnItems":[{"runId":"a","type":"error","status":"failed","failure":{"code":"workspace_preparation_failed"}},
        {"runId":"b","type":"command_execution","input":"Preparing workspace","status":"interrupted"},
        {"runId":"c","type":"error","status":"failed","failure":{"code":"workspace_preparation_failed"}}]}
      """)
    #expect(WorktreeSetup.retryableRuns(projection) == ["a", "b"])
  }
}
