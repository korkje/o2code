import T3Kit
import Testing

@testable import Preferences

/// The cases of T3's scopedSettings.test.ts.
struct RulesTests {
  private let rules: JSON = [
    "worktreeAfterDays": 12, "worktreeSettledAfterDays": .null, "worktreeOnDelete": true, "worktreeOnMerge": true,
    "worktreeUnchanged": false, "worktreeKeepWhen": "uncommitted-changes",
  ]

  @Test func editsTheEffectiveMachinePolicyWithoutChangingOtherMachinesRules() {
    let custom: JSON = ["worktreeCleanup": ["mode": "custom", "rules": rules]]
    let off: JSON = ["worktreeCleanup": ["mode": "off"]]
    let after = [custom, off].map { settings in
      Rules.cleanup(Rules.applying(Rules.patch("storageCleanup.worktreeOnDelete", to: false, in: settings), to: settings))
    }
    #expect(after[0] == rules.setting("worktreeOnDelete", false))
    #expect(
      after[1] == [
        "worktreeAfterDays": .null, "worktreeSettledAfterDays": .null, "worktreeOnDelete": false, "worktreeOnMerge": false,
        "worktreeUnchanged": false, "worktreeKeepWhen": "uncommitted-changes",
      ])
  }

  @Test func aMachinesOwnPolicyIsWhatItsRowsShow() {
    let settings: JSON = ["worktreeCleanup": ["mode": "custom", "rules": rules], "storageCleanup": ["worktreeAfterDays": 30]]
    #expect(Rules.value("storageCleanup.worktreeAfterDays", in: settings) == 12)
  }

  @Test func writesAProjectsOverrideIntoItsOwnEntry() {
    let settings: JSON = ["projectSettingsOverrides": ["project": ["enableAgentBrowserAccess": false]]]
    #expect(
      Rules.patch("defaultAutoPull", to: true, in: settings, project: "project")
        == ["projectSettingsOverrides": ["project": ["enableAgentBrowserAccess": false, "defaultAutoPull": true]]])
    #expect(
      Rules.patch("defaultAutoPull", to: true, in: [:], project: "laptop-project")
        == ["projectSettingsOverrides": ["laptop-project": ["defaultAutoPull": true]]])
  }

  @Test func clearsOverridesAndRemovesAnEmptiedEntry() {
    let settings: JSON = ["projectSettingsOverrides": ["project": ["defaultAutoPull": true, "enableAgentBrowserAccess": false]]]
    let one = Rules.reset("defaultAutoPull", in: settings, project: "project")
    #expect(one == ["projectSettingsOverrides": ["project": ["enableAgentBrowserAccess": false]]])
    let both = Rules.reset("enableAgentBrowserAccess", in: Rules.applying(one, to: settings), project: "project")
    #expect(both == ["projectSettingsOverrides": ["project": .null]])
    #expect(Rules.applying(both, to: Rules.applying(one, to: settings)) == ["projectSettingsOverrides": [:]])
  }

  @Test func completesAWritingStyleFieldFromTheValueInEffect() {
    let settings: JSON = [
      "sourceControlWritingStyle": ["mode": "conventional_commits", "customInstructions": "short", "followChangeRequestTemplates": false]
    ]
    let patch = Rules.patch("sourceControlWritingStyle.mode", to: "custom", in: settings, project: "project")
    #expect(
      patch["projectSettingsOverrides"]?["project"]?["sourceControlWritingStyle"]
        == ["mode": "custom", "customInstructions": "short", "followChangeRequestTemplates": false])
  }

  @Test func resettingTheWritingModeKeepsTheProjectsTemplateChoice() {
    let settings: JSON = [
      "projectSettingsOverrides": [
        "project": ["sourceControlWritingStyle": ["mode": "custom", "customInstructions": "", "followChangeRequestTemplates": false]]
      ]
    ]
    let patch = Rules.reset("sourceControlWritingStyle.mode", in: settings, project: "project")
    let style = patch["projectSettingsOverrides"]?["project"]?["sourceControlWritingStyle"]
    #expect(style?["mode"] == "repo_conventions")
    #expect(style?["followChangeRequestTemplates"] == false)
  }

  @Test func aModelSelectionReplacesTheOldOptions() {
    let old: JSON = ["instanceId": "codex", "model": "a", "options": [["id": "reasoningEffort", "value": "high"]]]
    let new: JSON = ["instanceId": "codex", "model": "b"]
    let settings: JSON = ["textGenerationModelSelection": old]
    let patch = Rules.patch("textGenerationModelSelection", to: new, in: settings)
    #expect(Rules.applying(patch, to: settings)["textGenerationModelSelection"] == new)
  }

  @Test func nullIsAProjectsOwnChoiceOnlyWhereItMeansSomething() {
    let own = Rules.patch("defaultModelSelection", to: .null, in: [:], project: "p")
    #expect(own == ["projectSettingsOverrides": ["p": ["defaultModelSelection": .null]]])
    let settings: JSON = ["projectSettingsOverrides": ["p": ["defaultThreadEnvMode": "worktree"]]]
    #expect(Rules.patch("defaultThreadEnvMode", to: .null, in: settings, project: "p") == ["projectSettingsOverrides": ["p": .null]])
  }

  @Test func aDroppedKeyIsNoticedUnlessItIsTheDefault() {
    #expect(Rules.dropped(["reviewGuidesEnabled": true], by: [:]))
    #expect(!Rules.dropped(["reviewGuidesEnabled": false], by: [:]))
    #expect(!Rules.dropped(["reviewGuidesEnabled": true], by: ["reviewGuidesEnabled": true]))
  }

  @Test func saysWhichMachinesDidNotSave() {
    #expect(Rules.failure(failed: [], saved: ["Server"]) == nil)
    #expect(Rules.failure(failed: [("Server", "No.")], saved: []) == "The settings could not be saved. No.")
    #expect(Rules.failure(failed: [("Server", "No.")], saved: ["Laptop"]) == "Not saved on 1 machine.\nServer: No.\nSaved on: Laptop.")
    #expect(Failures.headline("Expected \"static\"\n  at [\"patch\"]") == "Expected \"static\"")
  }

  @Test func locksASettingItsFieldsAndWhatHoldsIt() {
    #expect(Rules.isLocked("storageCleanup.logsAfterDays", by: ["storageCleanup"]))
    #expect(Rules.isLocked("storageCleanup", by: ["storageCleanup.logsAfterDays"]))
    #expect(!Rules.isLocked("storageCleanupOther", by: ["storageCleanup"]))
  }

  @Test func machinesThatDifferShareNoValue() {
    #expect(Rules.common([true, true]) == true)
    #expect(Rules.common([true, false]) == nil)
  }

  @Test(arguments: [("7", 7), (" 30 ", 30), ("1", 1), ("90", 90)])
  func takesDaysInRange(text: String, days: Int) {
    #expect(Days.days(text, in: 1...90) == days)
  }

  @Test(arguments: ["0", "91", "", "3.5", "a week"])
  func putsBackDaysOutOfRange(text: String) {
    #expect(Days.days(text, in: 1...90) == nil)
  }
}
