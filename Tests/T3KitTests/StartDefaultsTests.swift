import Testing

@testable import T3Kit

@Suite struct StartDefaultsTests {
  private func project(_ more: [String: JSON] = [:]) -> Project {
    Project(.object(["id": "p", "workspaceRoot": "/p"].merging(more) { $1 }))!
  }

  @Test func usesWhatTheServerSays() {
    let start = StartDefaults(
      settings: ["defaultRuntimeMode": "approval-required", "defaultThreadEnvMode": "worktree", "defaultModelSelection": ["instanceId": "codex", "model": "m"]],
      project: project())
    #expect(start.mode == .askFirst)
    #expect(start.inNewWorktree == true)
    #expect(start.model == ModelChoice(agentId: "codex", model: "m"))
  }

  @Test func aProjectGoesFirst() {
    let settings: JSON = [
      "defaultRuntimeMode": "full-access", "defaultThreadEnvMode": "worktree",
      "projectSettingsOverrides": ["p": ["defaultRuntimeMode": "auto-accept-edits", "defaultThreadEnvMode": "local"], "other": ["defaultRuntimeMode": "auto"]],
    ]
    let start = StartDefaults(settings: settings, project: project())
    #expect(start.mode == .acceptEdits)
    #expect(start.inNewWorktree == false)
  }

  @Test func olderProjectsKeepTheirOwnFields() {
    let old = project(["defaultThreadEnvMode": "worktree", "defaultModelSelection": ["instanceId": "claude", "model": "old"]])
    #expect(StartDefaults(settings: [:], project: old).inNewWorktree == true)
    #expect(StartDefaults(settings: [:], project: old).model?.model == "old")
    let folded = StartDefaults(settings: ["projectSettingsFolded": true], project: old)
    #expect(folded.inNewWorktree == nil)
    #expect(folded.model == nil)
  }

  @Test func withoutSettingsItIsT3sOwnDefault() {
    let start = StartDefaults(settings: [:], project: nil)
    #expect(start == StartDefaults(settings: ["defaultModelSelection": .null], project: project()))
    #expect(start.mode == .fullAccess && start.inNewWorktree == nil)
  }

  @Test func anUnknownModeAsksFirst() {
    #expect(StartDefaults(settings: ["defaultRuntimeMode": "something-new"], project: nil).mode == .askFirst)
  }
}
