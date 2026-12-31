import Foundation
import T3Kit

// T3's usage access: which agents still wait for an answer, and what saving one writes.

/// One agent, on one server, that waits for an answer.
struct AccessPrompt: Hashable, Identifiable {
  var serverId: String
  var serverName: String
  var instanceId: String
  var driver: String
  var id: String { "\(serverId)\u{0}\(instanceId)" }
}

/// One agent to ask about once, for every server that waits for it.
struct AccessAgent: Equatable, Identifiable {
  var driver: String
  var name: String
  var prompts: [AccessPrompt]
  var id: String { "\(driver)\u{0}\(name)" }
}

enum Access {
  /// A summary lists who was unanswered when its scan began, so it is checked against live settings.
  static func unanswered(_ requests: [AccessRequest], settings: JSON?, providers: [LimitProvider]?) -> [AccessRequest] {
    // An answer rewrites the agent from live settings, so nothing is asked before they load.
    guard let settings, let providers else { return [] }
    return requests.filter { request in
      settings["providerInstances"]?[request.instanceId]?["usageAccess"] == nil
        // One removed or turned off since the scan must not be saved back.
        && providers.contains { $0.instanceId == request.instanceId && $0.enabled }
    }
  }

  static func reads(_ driver: String) -> String {
    switch driver {
    case "claudeAgent", "grok", "antigravity": "Session history and sign-in"
    case "opencode": "Usage database and Go key"
    case "cursor": "Account usage from Grok Build"
    default: "Session history"
    }
  }

  static func name(_ provider: LimitProvider?, driver: String, instanceId: String) -> String {
    let given = provider?.displayName?.trimmingCharacters(in: .whitespaces) ?? ""
    let kind = LimitRules.displayNames[driver] ?? humanized(driver)
    if !given.isEmpty, given != kind { return given }
    if instanceId != driver, !humanized(instanceId).isEmpty { return humanized(instanceId) }
    return given.isEmpty ? kind : given
  }

  private static func humanized(_ slug: String) -> String {
    slug.split { $0 == "-" || $0 == "_" }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
  }

  static func agents(_ prompts: [AccessPrompt], providers: [String: [LimitProvider]]) -> [AccessAgent] {
    var agents: [AccessAgent] = []
    for prompt in prompts {
      let provider = providers[prompt.serverId]?.first { $0.instanceId == prompt.instanceId }
      let name = name(provider, driver: prompt.driver, instanceId: prompt.instanceId)
      if let index = agents.firstIndex(where: { $0.driver == prompt.driver && $0.name == name }) {
        agents[index].prompts.append(prompt)
      } else {
        agents.append(AccessAgent(driver: prompt.driver, name: name, prompts: [prompt]))
      }
    }
    return agents
  }

  /// The `server.updateSettings` payload that records one answer, keeping the agent's other settings.
  static func answer(_ prompt: AccessPrompt, settings: JSON, allow: Bool) -> JSON {
    var instance = settings["providerInstances"]?[prompt.instanceId]?.object ?? ["driver": .string(prompt.driver)]
    instance["usageAccess"] = allow ? "allowed" : "denied"
    return [
      "patch": [:],
      "providerInstanceMutation": ["operation": "upsert", "instanceId": .string(prompt.instanceId), "instance": .object(instance)],
    ]
  }
}
