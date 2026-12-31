import Foundation
import T3Kit

/// A newer version of an agent that T3 Code can install by itself. The rules are T3's.
nonisolated package struct AgentUpdate: Identifiable, Equatable, Sendable {
  package let driver: String
  /// The account the update goes through. All accounts of an agent share its program.
  package let instance: String
  package let current: String?
  package let latest: String
  package let isRunning: Bool
  /// What went wrong the last time, for as long as the machine reports it.
  package let problem: String?

  package var id: String { "\(driver)@\(latest)" }
  package var name: String { Self.names[driver] ?? driver }

  /// The same while it is being installed.
  package var running: AgentUpdate {
    AgentUpdate(driver: driver, instance: instance, current: current, latest: latest, isRunning: true, problem: nil)
  }

  private static let names = [
    "antigravity": "Antigravity", "codex": "Codex", "claudeAgent": "Claude", "cursor": "Grok Build", "githubCopilot": "GitHub Copilot", "grok": "Grok Build (legacy ACP)",
    "fx": "fx", "kiro": "Kiro", "muse": "Muse Code", "acpRegistry": "ACP Registry", "pi": "Pi", "opencode": "OpenCode",
  ]

  package static func list(_ providers: [JSON]) -> [AgentUpdate] {
    var order: [String] = []
    var chosen: [String: JSON] = [:]
    let behind = providers.filter(isBehind)
    for provider in behind {
      guard let driver = provider["driver"]?.string else { continue }
      guard let current = chosen[driver] else {
        order.append(driver)
        chosen[driver] = provider
        continue
      }
      // The agent's own account speaks for it, else the one checked last.
      if current["instanceId"]?.string == driver { continue }
      if provider["instanceId"]?.string == driver || (provider["checkedAt"]?.string ?? "") >= (current["checkedAt"]?.string ?? "") {
        chosen[driver] = provider
      }
    }
    return order.compactMap { driver in
      let accounts = behind.filter { $0["driver"]?.string == driver }
      // With accounts installed in different ways, one update would not reach them all.
      guard let provider = chosen[driver], let instance = provider["instanceId"]?.string,
        let latest = provider["versionAdvisory"]?["latestVersion"]?.string,
        accounts.allSatisfy({ $0["versionAdvisory"]?["canUpdate"]?.bool == true }),
        Set(accounts.map { $0["versionAdvisory"]?["updateCommand"]?.string }).count == 1
      else { return nil }
      let state = provider["updateState"]
      let status = state?["status"]?.string ?? ""
      return AgentUpdate(
        driver: driver, instance: instance, current: provider["versionAdvisory"]?["currentVersion"]?.string, latest: latest,
        isRunning: accounts.contains { ["queued", "running"].contains($0["updateState"]?["status"]?.string ?? "") },
        problem: ["failed", "unchanged"].contains(status) ? state?["message"]?.string ?? "The update did not finish." : nil)
    }
  }

  private static func isBehind(_ provider: JSON) -> Bool {
    provider["enabled"]?.bool == true && provider["versionAdvisory"]?["status"]?.string == "behind_latest"
      && provider["versionAdvisory"]?["latestVersion"]?.string != nil
      && !["broken", "unsupported"].contains(provider["compatibilityAdvisory"]?["latestVersionStatus"]?.string ?? "")
  }
}

extension Server {
  package var agentUpdates: [AgentUpdate] { status == .online ? AgentUpdate.list(providers) : [] }

  /// Updates an agent on the machine. Returns what went wrong, if anything.
  package func update(_ agent: AgentUpdate) async -> String? {
    guard let connection else { return "Not connected to \(name)." }
    do {
      let answer = try await connection.call(
        "server.updateProvider", ["provider": .string(agent.driver), "instanceId": .string(agent.instance)], limit: .seconds(600))
      let state = answer["providers"]?.array?.first { $0["instanceId"]?.string == agent.instance }?["updateState"]
      return state?["status"]?.string == "succeeded" ? nil : state?["message"]?.string ?? "The update did not finish."
    } catch {
      return error.localizedDescription.components(separatedBy: .newlines)[0]
    }
  }
}
