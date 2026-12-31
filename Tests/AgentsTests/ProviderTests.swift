import Foundation
import T3Kit
import Testing

@testable import Agents

/// Cases from T3's providerStatus, providerUpdate, providerModels, providerEnvironmentVariables,
/// providerInstanceIds and customModelEditor tests.

private func json(_ text: String) -> JSON { try! JSON.parse(text) }

private func provider(_ changes: JSON = [:]) -> Provider {
  let base: JSON = [
    "instanceId": "codex", "driver": "codex", "enabled": true, "installed": true, "version": "1.0.0", "status": "ready",
    "auth": ["status": "authenticated", "label": "ChatGPT"], "models": [],
  ]
  return Provider(base.patched(set: changes, reset: nil))
}

private func advisory(_ status: String, canUpdate: Bool = true, message: JSON = .null) -> JSON {
  [
    "status": .string(status), "currentVersion": "1.0.0", "latestVersion": "2.0.0",
    "updateCommand": "npm install -g fixture@latest", "canUpdate": .bool(canUpdate), "message": message,
  ]
}

@Suite struct SummaryTests {
  @Test func errorIsNotHiddenBehindEarlierSignIn() {
    let summary = Status.summary(provider(["status": "error", "message": "The provider process failed to start."]))
    #expect(summary == Summary(headline: "Unavailable", detail: "The provider process failed to start."))
  }

  @Test func signInFailureStaysActionableWhenStatusIsError() {
    let summary = Status.summary(provider(["status": "error", "auth": ["status": "unauthenticated"], "message": "Run codex login."]))
    #expect(summary == Summary(headline: "Not signed in", detail: "Run codex login."))
  }

  @Test func namesThePlanWithoutItsLastWord() {
    let summary = Status.summary(provider(["auth": ["status": "authenticated", "label": "ChatGPT Pro 200 Subscription"]]))
    #expect(summary.headline == "Signed in · ChatGPT Pro 200")
    #expect(Status.summary(provider(["auth": ["status": "authenticated", "label": "Claude Subscription"]])).headline
      == "Signed in · Claude Subscription")
    #expect(Status.summary(provider(["auth": ["status": "authenticated", "label": "Codex account"]])).headline == "Signed in")
  }

  @Test func versionLabels() {
    #expect(Status.versionLabel("1.2.3") == "v1.2.3")
    #expect(Status.versionLabel("agy_acp_server_20260301_1_rc") == "2026-03-01 rc")
    #expect(Status.versionLabel("nightly") == "nightly")
  }
}

@Suite struct UpdateTests {
  @Test func noCommandForAnIncompatibleLatestVersion() {
    let behind = advisory("behind_latest")
    let broken = provider([
      "versionAdvisory": behind, "compatibilityAdvisory": ["status": "supported", "latestVersionStatus": "broken", "message": .null],
    ])
    #expect(Status.advisory(broken) == nil)
    let fine = provider([
      "versionAdvisory": behind, "compatibilityAdvisory": ["status": "supported", "latestVersionStatus": "supported", "message": .null],
    ])
    #expect(Status.advisory(fine) != nil)
  }

  @Test func compatibilityShowsEvenWhenCurrent() {
    let message = "This version drops turns. Use 1.9.0."
    let found = Status.advisory(provider([
      "versionAdvisory": advisory("current"),
      "compatibilityAdvisory": [
        "status": "broken", "latestVersionStatus": "broken", "message": .string(message), "recommendedVersion": "1.9.0",
      ],
    ]))
    #expect(found == Status.Advisory(title: "Known broken version", detail: message, isStrong: true, targetVersion: "1.9.0"))
    let graceful = Status.advisory(provider([
      "compatibilityAdvisory": ["status": "graceful", "message": .null, "recommendedVersion": .null, "recommendedRange": ">=2.1.0"],
    ]))
    #expect(graceful == Status.Advisory(title: "Limited support", detail: "Use >=2.1.0 for full support."))
  }

  @Test func updateButtonOnlyWhereT3CanRunIt() {
    #expect(Status.version(provider(), enabled: true).advisory == nil)
    let behind = Status.version(provider(["versionAdvisory": advisory("behind_latest")]), enabled: true)
    #expect(behind.run?.label == "Update Now")
    let byHand = Status.version(provider(["versionAdvisory": advisory("behind_latest", canUpdate: false)]), enabled: true)
    #expect(byHand.run == nil)
    #expect(byHand.advisory?.updateCommand == "npm install -g fixture@latest")
  }

  @Test func progressAndFailure() {
    let running = Status.version(provider(["updateState": ["status": "running", "message": .null]]), enabled: true)
    #expect(running.progress == "Starting update")
    let failed = Status.version(provider(["updateState": ["status": "failed", "message": "npm said no."]]), enabled: true)
    #expect(failed.problem == "npm said no.")
  }
}

private func model(_ slug: String, custom: Bool = false) -> ProviderModel { ProviderModel(slug: slug, isCustom: custom) }

@Suite struct ModelTests {
  @Test func movesOnlyWithinItsGroup() {
    let rows = Models.rows(Models.Lists(
      models: ["a", "b", "c", "d"].map { model($0) }, hidden: ["b"], favorites: ["d", "gone"], order: ["c"]))
    #expect(rows.map(\.id) == ["d", "gone", "c", "a", "b"])
    #expect(rows.map(\.group) == [.favorite, .favorite, .visible, .visible, .hidden])
    #expect(Models.moving(rows, "a", to: 0) == ["d", "gone", "a", "c", "b"])
    #expect(Models.moving(rows, "c", by: -1) == nil)
    #expect(Models.moving(rows, "a", by: 1) == nil)
  }

  @Test func hidesOnlyWhatTheFilterLeavesAndNeverFoldsFavoritesOrCustom() {
    let lists = Models.Lists(
      models: (0..<40).map { model("m\($0)") } + [model("m-mine", custom: true)], hidden: ["m31"], favorites: ["m39", "m-gone"])
    let filtered = Models.bulkHide(Models.rows(lists, query: "m3"))
    #expect(filtered.hidden)
    #expect(filtered.slugs == ["m39", "m3", "m30", "m32", "m33", "m34", "m35", "m36", "m37", "m38"])
    let shown = Models.bulkHide(Models.rows(lists, query: "m31"))
    #expect(!shown.hidden)
    #expect(shown.slugs == ["m31"])
    let folded = Models.folded(Models.rows(lists), keeping: ["m30"]).map(\.id)
    #expect(folded.count == 22)
    #expect(["m39", "m-gone", "m30", "m-mine"].allSatisfy(folded.contains))
  }

  @Test func countsAndForgetting() {
    let settings = json(
      #"{"favorites":[{"provider":"codex","model":"x"}],"providerModelPreferences":{"codex":{"hiddenModels":["y"],"modelOrder":["y","x"]}}}"#)
    let lists = Models.lists(provider: "codex", models: [model("x"), model("y")], settings: settings)
    #expect(Models.counts(lists) == "2 models · 1 favorite · 1 hidden")
    let patch = Models.forgetPatch(provider: "codex", slug: "x", settings: settings)
    #expect(patch == json(
      #"{"setModelFavorites":[{"provider":"codex","model":"x","favorite":false}],"setProviderModelOrder":{"provider":"codex","modelOrder":["y"]}}"#))
  }

  @Test func savedCustomModelsShowBeforeTheServerListsThem() {
    let shown = Models.forDisplay([model("a"), model("old", custom: true)], config: ["customModels": ["mine", "a"]])
    #expect(shown.map(\.slug) == ["a", "mine"])
  }
}

@Suite struct CustomModelTests {
  @Test func roundTripsAndMarksTheDefault() {
    let entry = Custom.entry(
      slug: "my-model", name: " My Model ",
      options: [
        Custom.Option(
          name: "reasoningEffort", label: "Reasoning",
          choices: [Custom.Choice(value: "low", label: "Low"), Custom.Choice(value: "high", isDefault: true)]),
        Custom.Option(name: "fastMode", label: "Fast Mode", isSwitch: true),
      ])
    #expect(entry.name == "My Model")
    #expect(entry.options == [
      json(#"{"id":"reasoningEffort","label":"Reasoning","type":"select","options":[{"id":"low","label":"Low"},{"id":"high","label":"high","isDefault":true}],"currentValue":"high"}"#),
      json(#"{"id":"fastMode","label":"Fast Mode","type":"boolean"}"#),
    ])
    let reopened = Custom.options(entry.options)
    #expect(reopened.map(\.name) == ["reasoningEffort", "fastMode"])
    #expect(reopened[0].choices.map(\.isDefault) == [false, true])
    #expect(Custom.entries([entry.setting]) == [entry])
    #expect(Custom.Entry(slug: "a", name: "a").setting == "a")
  }

  @Test func refusesBadModels() {
    #expect(Custom.problem(slug: " ", models: [], saved: []) == "Enter a model ID.")
    #expect(Custom.problem(slug: "a", models: [model("a")], saved: []) == "That model is already built in.")
    #expect(Custom.problem(slug: "a", models: [], saved: [Custom.Entry(slug: "a", name: "a")]) == "That custom model is already saved.")
    #expect(Custom.problem(options: [Custom.Option()]) == "Option 1 needs an id.")
    #expect(Custom.problem(options: [Custom.Option(name: "x", label: "X")]) == "Option 1 needs at least one choice.")
  }
}

@Suite struct VariableTests {
  private let stored = Variable(name: "FAKE_API_KEY", value: "", sensitive: true, redacted: true)
  private let plain = Variable(name: "BASE_URL", value: "https://example.com", sensitive: false)

  @Test func signInKeyIsWrittenAsASecret() {
    let list = Variables.settingKey([plain], name: "CURSOR_API_KEY", to: "  made-up  ")
    #expect(list == [plain, Variable(name: "CURSOR_API_KEY", value: "made-up", sensitive: true)])
    let replaced = Variables.settingKey(
      [Variable(name: "CURSOR_API_KEY", value: "", sensitive: true, redacted: true)], name: "CURSOR_API_KEY", to: "new")
    #expect(replaced == [Variable(name: "CURSOR_API_KEY", value: "new", sensitive: true)])
  }

  @Test func keepsAStoredSecretUntilReplaced() throws {
    let list = [stored, plain]
    let kept = try Variables.edit(list, original: stored.name, name: "RENAMED", value: nil, sensitive: false).get()
    #expect(kept == list)
    let replaced = try Variables.edit(list, original: stored.name, name: "RENAMED", value: "new", sensitive: false).get()
    #expect(replaced == [Variable(name: "RENAMED", value: "new", sensitive: false), plain])
  }

  @Test func refusesNamesThatAreInvalidTakenOrPinned() {
    func issue(_ name: String) -> Variables.Issue? {
      switch Variables.edit(
        [stored, plain], original: nil, name: name, value: "x", sensitive: true, fieldNames: ["KIRO_API_KEY"],
        managedNames: ["HTTPS_PROXY"])
      {
      case .success: nil
      case .failure(let issue): issue
      }
    }
    #expect(issue("1ST") == .name)
    #expect(issue("BASE_URL") == .duplicate)
    #expect(issue("KIRO_API_KEY") == .field)
    #expect(issue("HTTPS_PROXY") == .managed)
  }
}

@Suite struct InstanceTests {
  @Test func availableIDsStayWithinTheLimit() {
    let existing: Set = ["acpRegistry_gemini", "acpRegistry_gemini_2"]
    #expect(Instances.availableID({ "acpRegistry_\($0)" }, label: "gemini", taken: existing) == "acpRegistry_gemini_3")
    let long = "acpRegistry_" + String(repeating: "a", count: 48)
    #expect(Instances.availableID({ _ in long }, label: "ignored", taken: [long]).count == 62)
  }

  @Test func newProvidersGetAFreeNameAndID() {
    let taken = Instances.takenIDs([:])
    #expect(Instances.defaultName(driver: "claudeAgent", taken: taken) == "Claude 2")
    #expect(Instances.newID(driver: "codex", label: "Work Account", taken: taken) == "codex_work_account")
    #expect(Instances.newInstance(driver: "codex", label: "Work", config: nil)
      == json(#"{"driver":"codex","enabled":true,"displayName":"Work","config":{"setupMode":"existing"}}"#))
    #expect(Instances.idProblem("1x", taken: []) != nil)
    #expect(Instances.idProblem("codex", taken: taken) == "Another provider already uses the ID codex. Choose a different one.")
  }

  @Test func listsDriversInOrderWithTheirOwnSlotFirst() {
    let settings = json(
      #"{"providerInstances":{"codex_work":{"driver":"codex"},"opencode_b":{"driver":"opencode","enabled":true},"odd":{"driver":"newer"}}}"#)
    let rows = Instances.rows(settings: settings, reported: [])
    #expect(rows.map(\.id) == ["codex", "codex_work", "claudeAgent", "opencode_b", "odd"])
    #expect(Instances.rows(settings: [:], reported: ["cursor"]).map(\.id) == ["codex", "claudeAgent"])
  }

  @Test func turningOnClearsAnOldOffFlag() {
    let instance = json(#"{"driver":"codex","config":{"enabled":false}}"#)
    #expect(!Instances.isEnabled(instance))
    #expect(Instances.isEnabled(Instances.setting(instance, enabled: true)))
  }

  @Test func turningOffTheTitleWriterResetsThatChoice() {
    let previous = json(#"{"driver":"codex","enabled":true}"#)
    let plan = Instances.update(
      "codex", previous: previous, next: Instances.setting(previous, enabled: false), textGenerationProvider: "codex")
    #expect(plan.patch["textGenerationModelSelection"]?["instanceId"] == "codex")
    #expect(Instances.update("codex", previous: previous, next: previous, textGenerationProvider: "codex").patch == [:])
  }

  @Test func removalSaysWhatGoes() {
    let added = Row(id: "codex_work", explicit: ["driver": "codex", "displayName": "Work"], driver: "codex")
    #expect(Instances.removalPrompt(added).question == "Remove the Work provider?")
    let own = Row(id: "opencode", explicit: ["driver": "opencode", "enabled": true], driver: "opencode", isDefault: true)
    #expect(Instances.removalPrompt(own).question == "Reset the OpenCode provider to its defaults?")
    #expect(Instances.removalPrompt(own).consequence.hasSuffix("It will also be turned off."))
  }

  @Test func configFieldsDropWhenEmptyOrDefault() {
    let claude = Driver.named("claudeAgent")!
    let compaction = claude.fields.first { $0.key == "idleCompaction" }!
    #expect(Driver.config(["idleCompaction": "off"], setting: compaction, to: "default") == [:])
    let after = claude.fields.first { $0.key == "autoCompactWindow" }!
    #expect(Driver.config([:], setting: after, to: "99") == nil)
    #expect(Driver.config([:], setting: after, to: "300000") == ["autoCompactWindow": "300000"])
    let antigravity = Driver.named("antigravity")!
    #expect(antigravity.fields(for: [:]).map(\.key) == ["authMethod", "binaryPath"])
    #expect(antigravity.fields(for: ["authMethod": "agent-platform"]).map(\.key)
      == ["authMethod", "apiKey", "gcpProject", "gcpLocation", "binaryPath"])
  }
}
