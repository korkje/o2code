import Testing

@testable import O2Core

@MainActor struct EditorsTests {
  @Test func plainviewIsOnlyFirstWhenChosen() {
    #expect(Editors.preferred(among: ["vscode", "file-manager", "plainview"], last: nil) == "vscode")
    #expect(Editors.preferred(among: ["file-manager", "plainview"], last: nil) == "file-manager")
    #expect(Editors.preferred(among: ["vscode", "file-manager", "plainview"], last: "plainview") == "plainview")
    #expect(Editors.name("plainview") == "Plainview")
  }

  @Test func theLineFollowsThePath() {
    #expect(Editors.argument("/a/b c.ts", line: 42) == "/a/b c.ts:42")
    #expect(Editors.argument("/a", line: nil) == "/a")
  }
}
