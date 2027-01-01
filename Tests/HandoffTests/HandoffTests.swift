import Foundation
import Testing

@testable import Handoff
import T3Kit

private func json(_ text: String) -> JSON {
  try! JSON.parse(text)
}

private func facts(_ text: String) -> MoveFacts { MoveFacts(json(text)) }

@Suite struct Departures {
  @Test func readsTheRecord() {
    let departure = Departure(json(#"{"state":"failed","handoffId":"h1","environmentId":"e","label":"Homelab","lastError":"The link expired."}"#))
    #expect(departure?.state == .failed)
    #expect(departure?.label == "Homelab")
    #expect(departure?.lastError == "The link expired.")
  }

  @Test func aNewerStateCountsAsNone() {
    #expect(Departure(json(#"{"state":"paused","label":"Homelab"}"#)) == nil)
    #expect(Departure(.null) == nil)
    #expect(Departure(nil) == nil)
  }

  @Test func startsOnlyWithoutAMoveUnderWay() {
    let states: [(Departure.State, start: Bool, closed: Bool)] = [
      (.pending, false, false), (.departing, false, true), (.departed, false, true), (.failed, true, false),
    ]
    for (state, start, closed) in states {
      let departure = Departure(json(#"{"state":"\#(state.rawValue)"}"#))
      #expect(Rules.canStart(departure) == start)
      #expect(departure?.closesComposer == closed)
    }
    #expect(Rules.canStart(nil))
  }
}

@Suite struct Refusals {
  @Test func anIdleThreadCanMove() {
    #expect(Rules.refusal("thread:a", facts(#"{"status":"idle"}"#)) == nil)
  }

  @Test func inTheServersWords() {
    #expect(Rules.refusal("thread:a", facts(#"{"archivedAt":"2026-01-01T00:00:00Z"}"#)) == "Unarchive the thread to move it.")
    #expect(Rules.refusal("thread:a", facts(#"{"status":"running"}"#)) == "The thread is running a turn. Stop it, then move it.")
    #expect(Rules.refusal("thread:a", facts(#"{"status":"idle","handoffBlocked":true}"#)) != nil)
    #expect(Rules.refusal("thread:a", facts(#"{"handoff":{"state":"pending"}}"#)) == "This thread's move is already pending.")
    #expect(Rules.refusal("thread:a", facts(#"{"handoff":{"state":"failed"}}"#)) == nil)
  }

  @Test func aLimitedLinkHoldsTheThreadUntilAdopted() {
    let fenced = facts(#"{"linkOrigin":{"access":"approval-required","label":"Studio"}}"#)
    #expect(Rules.refusal("thread:import:1", fenced)?.contains("normal thread") == true)
    #expect(Rules.refusal("thread:a", fenced) == "This thread was started over a limited link, so it cannot move to another machine.")
    #expect(Rules.awaitsAdoption("thread:import:1", fenced))
    #expect(!Rules.awaitsAdoption("thread:a", fenced))
    let adopted = facts(#"{"linkOrigin":{"access":"approval-required","adopted":true}}"#)
    #expect(Rules.refusal("thread:import:1", adopted) == nil)
    #expect(!Rules.isFenced(facts(#"{"linkOrigin":{"access":"full-access"}}"#)))
  }

  @Test func parkedBackgroundWorkIsNotARunningTurn() {
    let parked = facts(#"{"status":"running","pendingBackgroundTasks":[{"kind":"monitor","awaited":true}]}"#)
    #expect(facts(#"{"status":"running","pendingBackgroundTasks":[{"kind":"monitor"}]}"#).isRunning)
    #expect(!parked.isRunning)
    let agents = facts(#"{"status":"running","pendingBackgroundTasks":[{"kind":"subagent"}]}"#)
    #expect(Rules.refusal("thread:a", agents)?.hasPrefix("Background subagents") == true)
    #expect(facts(#"{"status":"failed","activityRunStatus":"running","pendingBackgroundTasks":[{"kind":"monitor"}]}"#).isRunning)
  }
}

@Suite struct Targets {
  let ready = Target(environmentId: "a", label: "A", projectId: "p")
  let choosing = Target(environmentId: "b", label: "B", reason: "Choose the destination project for this thread.", needsProject: true)
  let offline = Target(environmentId: "c", label: "C", reason: "Not answering right now.")

  @Test func readsAnOption() {
    let target = Target(json(#"{"environmentId":"e","label":"Homelab","projectId":null,"reason":"Several","projectSelectionRequired":true,"projectChoices":[{"id":"p","title":"harbor","workspaceRoot":"/h"}]}"#))
    #expect(target?.canTake == true)
    #expect(target?.choices == [ProjectChoice(id: "p", title: "harbor", path: "/h")])
    #expect(Target(json(#"{"label":"Nameless"}"#)) == nil)
  }

  @Test func picksTheOnlyMachineThatCanTake() {
    #expect(Target.preselected([ready, offline], preferred: nil) == ready)
    #expect(Target.preselected([ready, choosing], preferred: nil) == nil)
    #expect(Target.preselected([ready, choosing], preferred: "b") == choosing)
    #expect(Target.preselected([ready, offline], preferred: "c") == ready)
    #expect(Target.preselected([offline], preferred: nil) == nil)
  }

  @Test func aCardStartsOnTheAgentsSuggestion() {
    #expect(Target.requested([ready, choosing], wanted: "b") == choosing)
    #expect(Target.requested([ready], wanted: nil) == nil)
    #expect(Target.requested([offline], wanted: "c") == nil)
  }

  @Test func choosesTheOnlyCloneOfTheRepository() {
    let one = ProjectChoice(id: "1", title: "one", path: "/1", repository: "host/repo")
    let other = ProjectChoice(id: "2", title: "two", path: "/2", repository: "host/other")
    #expect(Target.projects(choices: nil, there: [one, other], repository: "host/repo", picked: nil).chosen == one)
    #expect(Target.projects(choices: nil, there: [one, other], repository: "host/repo", picked: "2").chosen == other)
    #expect(Target.projects(choices: nil, there: [one, other], repository: nil, picked: nil).chosen == nil)
    let twin = ProjectChoice(id: "3", title: "three", path: "/3", repository: "host/repo")
    #expect(Target.projects(choices: nil, there: [one, twin], repository: "host/repo", picked: nil).chosen == nil)
    // The server's own choices come first, and it is left to the person to pick among them.
    let named = Target.projects(choices: [other], there: [one, other], repository: "host/repo", picked: nil)
    #expect(named.candidates.map(\.id) == ["2", "1"])
    #expect(named.chosen == nil)
  }

  @Test func readsAnAgentsRequest() {
    let request = MoveRequest(json(#"{"type":"handoff_request","id":"i","handoffStatus":"pending","environmentId":"e"}"#))
    #expect(request?.status == "pending")
    #expect(request?.environmentId == "e")
    #expect(MoveRequest(json(#"{"type":"user_input_request","id":"i"}"#)) == nil)
  }
}

@Suite struct Links {
  let lan = "http://192.0.2.10:3000/"
  let local = "http://127.0.0.1:3000/"

  /// As T3's linkableMachines, which offers no machine by a loopback address.
  @Test func loopbackAddressesAreNeverLinkedThrough() {
    for address in ["http://localhost:1", "http://app.localhost", "http://127.0.0.1:1", "http://127.9.9.9", "http://[::1]:1"] {
      #expect(Addresses.isLoopback(address), "\(address)")
    }
    #expect(!Addresses.isLoopback(lan))
    #expect(Addresses.links(reported: [local], paired: URL(string: local)!).isEmpty)
  }

  @Test func reportedAddressesComeFirstWithoutRepeats() {
    #expect(
      Addresses.links(reported: ["http://192.0.2.10:3000", "https://box.example.invalid/"], paired: URL(string: lan)!)
        == ["http://192.0.2.10:3000", "https://box.example.invalid"])
  }
}

/// T3's own cases (packages/client-runtime/src/operations/projects.test.ts).
@Suite struct CloneFolders {
  @Test(arguments: [
    ("https://github.com/owner/repo.git", "repo"), ("https://github.com/owner/repo", "repo"), ("https://github.com/owner/repo/", "repo"),
    ("git@github.com:owner/repo.git", "repo"), ("ssh://git@github.com:22/owner/repo.git", "repo"),
    ("https://user@bitbucket.org/owner/repo.git", "repo"), ("https://dev.azure.com/org/project/_git/repo", "repo"),
    ("https://github.com/owner/repo.git?ref=main#readme", "repo"), ("/srv/git/repo.git", "repo"), (#"C:\src\repo.git"#, "repo"),
    ("git@github.com:repo.git", "repo"), ("git@forge.example:team/spec#2026.git", "spec#2026"), ("forge.example:team#1/spec.git", "spec"),
    ("ssh://git@forge.example/team#1/spec#2026.git", "spec#2026"),
    ("ssh://git@forge.example:2222/team#1/spec#2026.git?ref=main", "spec#2026"),
    ("ssh://git@forge.example/repos#2026/..", ""), ("ssh://git@forge.example/repos#2026/...git", ""),
    ("  https://github.com/owner/repo.git  ", "repo"), ("/srv/git/firmware#2.git", "firmware#2"), ("~/git/what?.git", "what?"),
    ("../firmware#2.git", "firmware#2"), (#"C:\src\firmware#2.git"#, "firmware#2"), ("github.com:owner/repo.git?ref=main", "repo"),
  ])
  func name(remote: String, folder: String) {
    #expect(CloneFolder.name(remote) == folder)
  }

  @Test func likeGhqOnlyWhenAskedAndSafe() {
    #expect(CloneFolder.path(remote: "git@github.com:owner/repo.git", likeGhq: false) == "repo")
    #expect(CloneFolder.path(remote: "git@github.com:owner/repo.git", likeGhq: true) == "github.com/owner/repo")
    #expect(CloneFolder.path(remote: "ssh://git@gitlab.com:2222/group/sub/repo.git", likeGhq: true) == "gitlab.com/group/sub/repo")
    #expect(CloneFolder.path(remote: "https://github.com/owner/../../repo", likeGhq: true) == "repo")
    #expect(CloneFolder.path(remote: "/srv/git/repo.git", likeGhq: true) == "repo")
    #expect(CloneFolder.path(remote: "ssh://git@forge.example/repos#2026/..", likeGhq: true) == "")
  }

  @Test func landsUnderTheMachinesBaseFolder() {
    let remote = "https://github.com/owner/repo.git"
    #expect(CloneFolder.destination(base: nil, remote: remote, likeGhq: false) == "~/repo")
    #expect(CloneFolder.destination(base: "Desktop/dev", remote: remote, likeGhq: false) == "~/Desktop/dev/repo")
    #expect(CloneFolder.destination(base: "/srv/code/", remote: remote, likeGhq: true) == "/srv/code/github.com/owner/repo")
  }

  @Test func keepsTheProjectsPlaceInTheRepository() {
    #expect(CloneFolder.subdirectory(root: "/w/repo", workspace: "/w/repo/apps/web") == "apps/web")
    #expect(CloneFolder.subdirectory(root: "/w/repo", workspace: "/w/repo") == "")
    #expect(CloneFolder.subdirectory(root: nil, workspace: "/w/repo") == "")
  }

  /// packages/shared/src/cloneUrl.test.ts
  @Test(arguments: [
    ("https://user:pa@ss@git.example.com/repo.git?token=1", "https://git.example.com/repo.git"),
    ("ssh://git@git.example.com/repo.git", "ssh://git@git.example.com/repo.git"),
    ("ssh://git:pa@ss@git.example.com:2222/repo.git", "ssh://git@git.example.com:2222/repo.git"),
    ("git+ssh://git:secret@git.example.com/repo.git", "git+ssh://git@git.example.com/repo.git"),
    ("notssh://token@git.example.com/repo.git", "notssh://git.example.com/repo.git"),
    ("ftp://git.example.com/repo.git?token=1", "ftp://git.example.com/repo.git"),
    ("ssh://git:secret@git.example.com/repo.git?token=1", "ssh://git@git.example.com/repo.git?token=1"),
    ("ftp://user:pa#ss@git.example.com/repo.git", "ftp://git.example.com/repo.git"),
    ("https://user:pa#ss@git.example.com/repo.git", "https://git.example.com/repo.git"),
    ("ssh://git:pa?ss@git.example.com/repo.git", "ssh://git@git.example.com/repo.git"),
    ("  https://user:secret@git.example.com/repo.git", "https://git.example.com/repo.git"),
    ("git@git.example.com:team/repo.git", "git@git.example.com:team/repo.git"),
    ("helper::https://user:secret@git.example.com/repo.git", "helper::https://git.example.com/repo.git"),
  ])
  func leavesALoginBehind(remote: String, expected: String) {
    #expect(CloneFolder.withoutCredentials(remote) == expected)
  }

  @Test(arguments: ["CON", "nul.txt", "COM1", "LPT0", "com¹", "CONIN$", "conout$", "aux .txt", "repo.", "repo "])
  func ghqRefusesFoldersThatWouldNotTravel(segment: String) {
    #expect(CloneFolder.repositoryPath("https://github.com/\(segment)/repo.git") == nil)
    #expect(CloneFolder.repositoryPath("https://\(segment)/owner/repo.git") == nil)
    #expect(CloneFolder.repositoryPath("https://github.com/owner/\(segment).git") == nil)
  }

  @Test func ghqFolders() {
    #expect(CloneFolder.repositoryPath("https://github.com/acme/repo.git") == "github.com/acme/repo")
    #expect(CloneFolder.repositoryPath("C:/repos/project.git") == nil)
    for prefix in ["https://host.example/", "ssh://git@host.example/"] {
      #expect(CloneFolder.repositoryPath("\(prefix)Research%20Tools/r%C3%A9sum%C3%A9.git") == "host.example/Research Tools/résumé")
      #expect(CloneFolder.repositoryPath("\(prefix)team/repo%2520name.git") == "host.example/team/repo%20name")
      #expect(CloneFolder.repositoryPath("\(prefix)team/%2e%2e/repo.git") == nil)
      #expect(CloneFolder.repositoryPath("\(prefix)team/repo%20.git") == nil)
      #expect(CloneFolder.repositoryPath("\(prefix)team/bad%FF.git") == nil)
    }
    #expect(CloneFolder.repositoryPath("git@forge.example:team#1/spec#2026.git") == "forge.example/team#1/spec#2026")
    #expect(CloneFolder.repositoryPath("ssh://git@forge.example:2222/team#1/spec#2026.git?ref=main") == "forge.example/team#1/spec#2026")
    #expect(CloneFolder.repositoryPath("ssh://git@forge.example/team/spec#100%.git") == "forge.example/team/spec#100%")
    #expect(CloneFolder.repositoryPath("https://forge.example/team/spec.git#readme") == "forge.example/team/spec")
    #expect(CloneFolder.repositoryPath("git@host.example:team/repo%20name.git") == "host.example/team/repo%20name")
  }
}
