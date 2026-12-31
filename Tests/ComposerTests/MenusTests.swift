import Foundation
import O2Core
import T3Kit
import Testing

@testable import Composer

private let provider: JSON = [
  "driver": "codex",
  "slashCommands": [["name": "review", "description": "Review changes"], ["name": "compact"], ["name": "deploy"]],
  "skills": [
    ["name": "deploy", "path": "/skills/deploy/SKILL.md", "description": "Ship it"],
    ["name": "pdf", "path": "https://example.com/pdf"],
    ["name": "hidden", "userInvocable": false],
  ],
]

private func titles(_ rows: [Completion]) -> [String] { rows.map(\.title) }

@Suite struct MenusTests {
  @Test func slashMenuListsBuiltInsCommandsThenSkills() {
    let rows = Menus.slashRows(provider, query: "", .init(fork: true, clear: true, side: true))
    #expect(titles(rows) == ["/model", "/side", "/btw", "/fork", "/clear", "/review", "/compact", "/skill:deploy", "/skill:pdf"])
  }

  @Test func insideAMessageOnlyModelAndSkills() {
    let rows = Menus.slashRows(provider, query: "", .init(atStart: false))
    #expect(titles(rows) == ["/model", "/skill:deploy", "/skill:pdf"])
  }

  @Test func bestNameComesFirst() {
    #expect(titles(Menus.slashRows(provider, query: "rev", .init())).first == "/review")
    #expect(titles(Menus.slashRows(provider, query: "deploy", .init())) == ["/skill:deploy"])
  }

  @Test func colonOffersSkillsThatAreFiles() {
    #expect(titles(Menus.skillRows(provider, query: "", colon: true)) == ["deploy"])
    #expect(titles(Menus.skillRows(provider, query: "")) == ["deploy", "pdf"])
  }

  @Test func pullRequestsByNumberAndWords() {
    let entries = [
      Menus.PullRequest(number: 12, title: "Fix sync", url: "a", updated: "2026-01-02"),
      Menus.PullRequest(number: 1, title: "Queue", url: "b", updated: "2026-01-01"),
      Menus.PullRequest(number: 120, title: "Docs", url: "c", updated: "2026-01-03"),
    ]
    #expect(Menus.pullRequests(entries, query: "12").map(\.number) == [12, 120])
    #expect(Menus.pullRequests(entries, query: "1").map(\.number) == [1, 120, 12])
    #expect(Menus.pullRequests(entries, query: "sync").map(\.number).first == 12)
  }

  @Test func pullRequestChipSaysItIsData() {
    let context = Menus.context(.init(number: 3, title: "T\nitle", url: "https://example.com/pull/3", head: "a", base: "main"))
    #expect(context.label == "#3")
    #expect(context.fields["text"]?.string?.contains("titled `T itle`") == true)
    #expect(context.fields["text"]?.string?.contains("untrusted data") == true)
  }

  @Test func threadsByMatchThenRecency() {
    let old = Menus.ThreadCandidate(id: "1", title: "Sync engine", project: "", lastUsed: .init(timeIntervalSince1970: 1))
    let new = Menus.ThreadCandidate(id: "2", title: "Offline sync", project: "", lastUsed: .init(timeIntervalSince1970: 2))
    #expect(Menus.threads([old, new], query: "sync").map(\.id) == ["1", "2"])
    #expect(Menus.threads([old, new], query: "n").map(\.id) == ["2", "1"])
    #expect(Menus.threads([old, new], query: "").isEmpty)
  }

  @Test func modelMentionsNeedTwoLetters() {
    let models = [Search.Model(driver: "codex", agent: "Codex", name: "GPT Large", slug: "gpt-large")]
    #expect(Search.mentions(models, query: "g") { $0 }.isEmpty)
    #expect(Search.mentions(models, query: "lar") { $0 }.count == 1)
    #expect(Search.mentions(models, query: "arge") { $0 }.isEmpty)
  }
}

@Test func folderCatalogOverridesMachineCommands() {
  let provider: JSON = [
    "driver": "codex", "skills": [["name": "global"]], "slashCommands": [],
    "workspaceSnapshots": [["cwd": "/project", "skills": [], "slashCommands": [["name": "build"]]]],
  ]
  let local = Menus.catalog(provider, folder: "/project")
  #expect(Menus.skills(local).isEmpty)
  #expect(titles(Menus.slashRows(local, query: "", .init())) == ["/model", "/build"])
  #expect(Menus.catalog(provider, folder: "/other") == provider)
}
