import Foundation
import T3Kit

/// A secret T3 keeps, by name. Its value stays on the machine.
struct SavedSecret: Identifiable, Equatable {
  enum Place: Equatable {
    case variable(provider: String)
    case field(provider: String, key: String)
    case serverVariable(server: String, name: String)
    case clientSecret(server: String)
  }
  var name: String
  var owner: String
  var place: Place
  /// Set when a secret provider holds the value: which one, and where in it.
  var reference: (provider: String, path: String)?
  var id: String { "\(place)" }

  static func == (a: SavedSecret, b: SavedSecret) -> Bool {
    a.name == b.name && a.owner == b.owner && a.place == b.place && a.reference?.path == b.reference?.path
      && a.reference?.provider == b.reference?.provider
  }
}

enum Secrets {
  /// What a machine sends in place of a saved password.
  static let redacted = "••••••"

  static func isStored(_ value: JSON?) -> Bool {
    if let text = value?.string { return !text.isEmpty }
    return value?["reference"] != nil
  }

  private static func reference(_ value: JSON?) -> (String, String)? {
    value?["reference"]?.string.map { (value?["provider"]?.string ?? "", $0) }
  }

  /// Every secret in the settings: variables and passwords of agents, and those of MCP servers.
  static func saved(_ settings: JSON?) -> [SavedSecret] {
    var secrets: [SavedSecret] = []
    for (id, instance) in (settings?["providerInstances"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
      let owner = Instances.name(instance)
      for variable in Variable.list(instance) where variable.sensitive && (variable.redacted || isStored(variable.value)) {
        secrets.append(SavedSecret(name: variable.name, owner: owner, place: .variable(provider: id), reference: reference(variable.value)))
      }
      let driver = Driver.named(instance["driver"]?.string ?? "")
      for field in driver?.fields ?? [] where field.kind == .password && isStored(instance["config"]?[field.key]) {
        secrets.append(SavedSecret(
          name: field.title, owner: owner, place: .field(provider: id, key: field.key), reference: reference(instance["config"]?[field.key])))
      }
    }
    for (server, config) in (settings?["mcpServers"]?.object ?? [:]).sorted(by: { $0.key < $1.key }) {
      let transport = config["transport"]
      for variable in transport?[transport?["type"]?.string == "http" ? "headers" : "env"]?.array ?? []
      where variable["sensitive"]?.bool == true && variable["valueRedacted"]?.bool == true {
        let name = variable["name"]?.string ?? ""
        secrets.append(SavedSecret(name: name, owner: "MCP server \(server)", place: .serverVariable(server: server, name: name)))
      }
      if transport?["oauth"]?["clientSecret"]?["valueRedacted"]?.bool == true {
        secrets.append(SavedSecret(name: "Client secret", owner: "MCP server \(server)", place: .clientSecret(server: server)))
      }
    }
    return secrets
  }

  /// The write that replaces a secret, or removes it when the value is nil. Nil when its owner is gone.
  static func write(_ secret: SavedSecret, value: String?, settings: JSON?) -> (patch: JSON, mutation: JSON?)? {
    func upsert(_ id: String, _ change: (JSON) -> JSON) -> (patch: JSON, mutation: JSON?)? {
      guard let instance = settings?["providerInstances"]?[id] else { return nil }
      return ([:], ["operation": "upsert", "instanceId": .string(id), "instance": change(instance)])
    }
    func server(_ name: String, _ change: (JSON) -> JSON) -> (patch: JSON, mutation: JSON?)? {
      guard let config = settings?["mcpServers"]?[name], let transport = config["transport"] else { return nil }
      return (["mcpServers": [name: config.with("transport", change(transport))]], nil)
    }
    switch secret.place {
    case .variable(let id):
      return upsert(id) { instance in
        var list = Variable.list(instance)
        guard let index = list.firstIndex(where: { $0.name == secret.name }) else { return instance }
        if let value {
          list[index] = Variable(name: secret.name, value: value, sensitive: true)
        } else {
          list.remove(at: index)
        }
        return Variables.instance(instance, with: list)
      }
    case .field(let id, let key):
      return upsert(id) { $0.with("config", ($0["config"] ?? [:]).with(key, value.map(JSON.string))) }
    case .serverVariable(let name, let variable):
      return server(name) { transport in
        let kind = transport["type"]?.string == "http" ? "headers" : "env"
        let list = (transport[kind]?.array ?? []).compactMap { entry -> JSON? in
          guard entry["name"]?.string == variable else { return entry }
          return value.map { ["name": .string(variable), "value": .string($0), "sensitive": true] }
        }
        return transport.with(kind, .array(list))
      }
    case .clientSecret(let name):
      return server(name) { transport in
        let secret = value.map { JSON.object(["value": .string($0), "sensitive": true]) }
        return transport.with("oauth", (transport["oauth"] ?? [:]).with("clientSecret", secret))
      }
    }
  }

  // MARK: Secret providers

  static func providerID(_ name: String, taken: Set<String>) -> String {
    var slug = name.lowercased().replacing(/[^a-z0-9]+/, with: "-").trimmingCharacters(in: ["-"])
    slug = String(slug.prefix(64)).trimmingCharacters(in: ["-"])
    // A name without Latin letters or digits takes the first free plain ID.
    if slug.isEmpty || slug.first?.isNumber == true {
      var number = 1
      while taken.contains(number == 1 ? "one-password" : "one-password-\(number)") { number += 1 }
      return number == 1 ? "one-password" : "one-password-\(number)"
    }
    return slug
  }

  /// What the form for a 1Password provider still misses.
  static func providerProblems(name: String, account: String, editing: Bool, taken: Set<String>) -> (name: String?, account: String?) {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    var nameProblem: String?
    if trimmed.isEmpty {
      nameProblem = "Enter a name."
    } else if !editing, taken.contains(providerID(trimmed, taken: taken)) {
      nameProblem = "A secret provider with this name exists."
    }
    return (nameProblem, account.trimmingCharacters(in: .whitespaces).isEmpty ? "Enter the 1Password account." : nil)
  }

  static func providerPatch(id: String, name: String, account: String) -> JSON {
    ["secretProviders": [id: [
      "kind": "one_password", "label": .string(name.trimmingCharacters(in: .whitespaces)),
      "config": ["account": .string(account.trimmingCharacters(in: .whitespaces))],
    ]]]
  }

  /// What reads from a secret provider, by name.
  static func uses(of provider: String, settings: JSON?) -> [String] {
    saved(settings).filter { $0.reference?.provider == provider }.map { "\($0.owner): \($0.name)" }
  }
}

/// An agent's request for a secret, as its thread holds it.
struct SecretRequest: Identifiable, Equatable {
  struct Input: Identifiable, Equatable {
    var key: String
    var label: String
    var placeholder = ""
    var secret = true
    var optional = false
    var id: String { key }
  }

  var id: String
  var threadID: String
  var label: String
  var reason: String
  var link: URL?
  var toFile: Bool
  var fields: Bool
  var inputs: [Input]
  /// `pending`, `saved`, `declined` or `cancelled`.
  var status: String
  /// Carried over from the thread this one came from, where it has to be answered.
  var isInherited: Bool

  init?(_ item: JSON, inherited: Bool = false) {
    guard item["type"]?.string == "secret_request", let id = item["id"]?.string else { return nil }
    self.id = id
    threadID = item["threadId"]?.string ?? ""
    label = item["label"]?.string ?? "Secret"
    reason = (item["reason"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    toFile = item["delivery"]?.string == "file"
    status = item["secretStatus"]?.string ?? ""
    isInherited = inherited
    link = Self.link(url: item["url"]?.string, reason: reason)
    if let list = item["fields"]?.array {
      fields = true
      inputs = list.compactMap { field in
        guard let name = field["name"]?.string else { return nil }
        let optional = field["optional"]?.bool == true
        let label = field["label"]?.string ?? name
        return Input(
          key: name, label: optional ? "\(label) (optional)" : label, placeholder: field["placeholder"]?.string ?? "",
          secret: field["secret"]?.bool != false, optional: optional)
      }
    } else {
      fields = false
      inputs = [Input(key: "", label: label, placeholder: item["placeholder"]?.string ?? "Paste the secret")]
    }
  }

  /// The page to get the secret from: the request's own, else the only link in its reason.
  static func link(url: String?, reason: String) -> URL? {
    if let url { return WebAddress.url(url) }
    let found = reason.matches(of: /https?:\/\/[^\s<>"'`\[\]()*]+/).map {
      String($0.output).trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?_"))
    }
    return Set(found).count == 1 ? WebAddress.url(found[0]) : nil
  }

  var privacyNote: String {
    if !toFile { return "Stored securely, never shown to the agent" }
    return fields
      ? "Kept out of chat, in private files this agent's commands can read for 24 hours"
      : "Kept out of chat, in a private file this agent's commands can read for 24 hours"
  }

  var outcome: String? {
    switch status {
    case "pending": isInherited ? "Waiting for an answer in the original thread" : nil
    case "saved": "Saved securely and kept private"
    case "declined": "Declined"
    case "cancelled": "Request ended"
    default: "Request ended"
    }
  }

  /// The answer to send, or nil while something required is missing.
  func answer(_ values: [String: String]) -> JSON? {
    var filled: [String: JSON] = [:]
    for input in inputs {
      let value = (values[input.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if value.isEmpty {
        if !input.optional { return nil }
      } else {
        filled[input.key] = .string(value)
      }
    }
    return payload(fields ? ["type": "save", "values": .object(filled)] : ["type": "save", "secret": filled[""] ?? ""])
  }

  /// The first secret that is still missing.
  func emptySecret(_ values: [String: String]) -> String? {
    inputs.first { $0.secret && (values[$0.key] ?? "").allSatisfy(\.isWhitespace) }?.key
  }

  var decline: JSON { payload(["type": "decline"]) }

  private func payload(_ answer: JSON) -> JSON { ["threadId": .string(threadID), "turnItemId": .string(id), "answer": answer] }

  private static let failures = [
    "load_failed": "Could not load the secret request.",
    "not_found": "This secret request no longer exists.",
    "already_answered": "This secret request was already answered.",
    "fields_mismatch": "This request asks for different values. Update the app and try again.",
    "agent_stopped": "The agent that asked has stopped, so this secret can't be used.",
    "store_failed": "Could not store the secret.",
    "reference_unreadable": "Could not read the secret from the secret provider.",
    "record_failed": "Saved the secret, but could not update the request.",
  ]

  /// Only words chosen here are shown: a server's own text could repeat what was typed.
  static func failure(_ error: Error) -> String {
    if case ConnectionError.rejected(let cause) = error, let reason = reason(in: cause), let text = failures[reason] { return text }
    return "Could not answer the request. Try again."
  }

  private static func reason(in json: JSON) -> String? {
    if json["_tag"]?.string == "SecretRequestError" { return json["reason"]?.string }
    if let list = json.array { return list.lazy.compactMap(reason).first }
    return ["error", "defect", "cause"].lazy.compactMap { json[$0].flatMap(reason) }.first
  }
}
