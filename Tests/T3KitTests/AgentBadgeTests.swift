import Testing

@testable import T3Kit

struct AgentBadgeTests {
  private func agents(_ names: [(String, String)]) -> [Agent] {
    Agent.list(.array(names.map { ["instanceId": .string($0.1), "driver": .string($0.0), "displayName": .string($0.1)] }))
  }

  @Test func tellsAccountsOfTheSameAgentApart() {
    let all = agents([("claude", "Claude"), ("claude", "Claude Work"), ("claude", "Claude side project"), ("codex", "Codex")])
    #expect(all.map { $0.badge(among: all) } == [nil, "W", "SP", nil])
  }

  @Test func leavesTwoOfTheSameNameAlone() {
    let all = agents([("codex", "Codex"), ("codex", "Codex")])
    #expect(all.allSatisfy { $0.badge(among: all) == nil })
  }
}
