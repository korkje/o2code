import T3Kit
import Testing

@testable import Usage

// The cases of T3's usageAccess.test.ts that apply here.

@Suite struct AccessTests {
  private let requests = [AccessRequest(instanceId: "codex", driver: "codex"), AccessRequest(instanceId: "codex_work", driver: "codex")]
  private let live = [
    LimitProvider(instanceId: "codex", driver: "codex"), LimitProvider(instanceId: "codex_work", driver: "codex"),
  ]

  @Test func asksAboutLiveAgentsWithoutAnAnswer() {
    #expect(Access.unanswered(requests, settings: ["providerInstances": [:]], providers: live).map(\.instanceId) == ["codex", "codex_work"])
    #expect(Access.unanswered(requests, settings: nil, providers: live).isEmpty)
  }

  @Test func dropsAnAgentAnsweredSinceTheScan() {
    let settings: JSON = ["providerInstances": ["codex": ["driver": "codex", "usageAccess": "denied"]]]
    #expect(Access.unanswered(requests, settings: settings, providers: live).map(\.instanceId) == ["codex_work"])
  }

  @Test func savingKeepsTheAgentsOtherSettings() {
    let prompt = AccessPrompt(serverId: "s", serverName: "S", instanceId: "codex", driver: "codex")
    let settings: JSON = ["providerInstances": ["codex": ["driver": "codex", "enabled": true]]]
    #expect(
      Access.answer(prompt, settings: settings, allow: true)["providerInstanceMutation"]?["instance"]
        == ["driver": "codex", "enabled": true, "usageAccess": "allowed"])
    #expect(
      Access.answer(prompt, settings: [:], allow: false)["providerInstanceMutation"]?["instance"]
        == ["driver": "codex", "usageAccess": "denied"])
  }

  @Test func asksOncePerAgentAcrossServers() {
    let prompts = ["a", "b"].map { AccessPrompt(serverId: $0, serverName: $0, instanceId: "claudeAgent", driver: "claudeAgent") }
    let agents = Access.agents(prompts, providers: [:])
    #expect(agents.map(\.name) == ["Claude"])
    #expect(agents[0].prompts.count == 2)
    #expect(Access.name(nil, driver: "codex", instanceId: "codex_work") == "Codex Work")
  }
}

struct ErrorTests {
  @Test func aServerWithoutTheMethodIsToldToUpdate() throws {
    let cause = try JSON.parse(#"[{"_tag":"Die","defect":"Unknown request tag: server.getUsageSummary"}]"#)
    #expect(UsageStore.describe(ConnectionError.rejected(cause)) == "This server needs an update to show usage.")
  }

  @Test func aMissingScopeSaysSo() throws {
    let cause = try JSON.parse(#"[{"_tag":"Fail","error":{"requiredScope":"diagnostics:read"}}]"#)
    #expect(UsageStore.describe(ConnectionError.rejected(cause)) == "This connection does not have access to diagnostics and usage.")
  }
}
