import Foundation
import T3Kit

/// What the add and edit form holds.
struct McpDraft: Equatable {
  struct Variable: Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var value = ""
    var sensitive = true
    /// The name a secret is stored under on the machine, which doesn't send its value.
    var savedAs: String?
    var keepsSavedValue: Bool { savedAs != nil && value.isEmpty }
  }

  var name = ""
  var isHTTP = false
  var command = ""
  var args: [String] = []
  var savedArgs: [String]?
  var eager = false
  var openedEager: Bool?
  var url = ""
  var variables: [Variable] = []
  var manualClient = false
  var clientID = ""
  var clientSecret = ""
  var secretSaved = false
  var secretRequired = false
  var issuer = ""
  var tokenEndpoint = ""

  init(name: String = "", transport: JSON? = nil) {
    self.name = name
    isHTTP = transport?["type"]?.string == "http"
    command = transport?["command"]?.string ?? ""
    args = (transport?["args"]?.array ?? []).compactMap(\.string)
    savedArgs = transport?["type"]?.string == "stdio" ? args : nil
    url = transport?["url"]?.string ?? ""
    variables = (transport?[isHTTP ? "headers" : "env"]?.array ?? []).compactMap(Variables.variable)
    if let oauth = transport?["oauth"] {
      manualClient = true
      clientID = oauth["clientId"]?.string ?? ""
      secretSaved = oauth["clientSecret"]?["valueRedacted"]?.bool == true
      clientSecret = secretSaved ? "" : oauth["clientSecret"]?["value"]?.string ?? ""
      issuer = oauth["issuer"]?.string ?? ""
      tokenEndpoint = oauth["tokenEndpoint"]?.string ?? ""
    }
  }
}

extension Variables {
  static func variable(_ json: JSON) -> McpDraft.Variable? {
    guard let name = json["name"]?.string else { return nil }
    return McpDraft.Variable(
      name: name, value: json["value"]?.string ?? "", sensitive: json["sensitive"]?.bool ?? false,
      savedAs: json["valueRedacted"]?.bool == true ? name : nil)
  }
}

struct McpProblem: Equatable {
  enum Field: Equatable { case name, command, url, issuer, tokenEndpoint, clientID, clientSecret, variable(UUID) }
  enum Reason: Equatable { case invalid, taken, missing, duplicate, name, value }
  var field: Field
  var reason: Reason

  var text: String {
    switch field {
    case .name:
      reason == .taken
        ? "T3 Code already has a server with this name." : "Use lowercase letters, digits, - and _, starting with a letter."
    case .command: "Enter the command that starts the server."
    case .url: reason == .missing ? "Enter the server's URL." : "Enter an http:// or https:// URL."
    case .clientID: "Enter the client ID you registered."
    case .clientSecret: "Enter the client secret again. It stays on the environment that has it."
    case .issuer, .tokenEndpoint: "Enter an http:// or https:// URL."
    case .variable:
      switch reason {
      case .name: "Give it a name without spaces."
      case .duplicate: "This name is already used above."
      default: "Enter a value, or remove it."
      }
    }
  }
}

enum Mcp {
  static let reserved: Set = ["t3-code", "t3-code-direct"]

  static func isName(_ name: String) -> Bool {
    name.wholeMatch(of: /[a-z][a-z0-9_-]*/) != nil && name.count <= 48 && !reserved.contains(name)
  }

  /// An address, which may be read from an environment variable such as `${MCP_URL}`.
  static func isHTTPAddress(_ url: String) -> Bool {
    let reference = /\$\{(?:env:)?[A-Za-z_][A-Za-z0-9_]*(?::-[^}]*)?\}/
    if url.prefixMatch(of: reference) != nil { return true }
    var filled = ""
    var rest = url[...]
    while let match = rest.firstMatch(of: reference) {
      filled += rest[..<match.range.lowerBound]
      filled += filled.contains(/:\d*$/) ? "0" : "x"
      rest = rest[match.range.upperBound...]
    }
    filled += rest
    return WebAddress.url(filled) != nil
  }

  static func problem(_ draft: McpDraft, taken: Set<String>) -> McpProblem? {
    let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !isName(name) { return McpProblem(field: .name, reason: .invalid) }
    if taken.contains(name) { return McpProblem(field: .name, reason: .taken) }
    if !draft.isHTTP, draft.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return McpProblem(field: .command, reason: .missing)
    }
    if draft.isHTTP {
      let url = draft.url.trimmingCharacters(in: .whitespacesAndNewlines)
      if url.isEmpty { return McpProblem(field: .url, reason: .missing) }
      if !isHTTPAddress(url) { return McpProblem(field: .url, reason: .invalid) }
      if draft.manualClient {
        if draft.clientID.trimmingCharacters(in: .whitespaces).isEmpty { return McpProblem(field: .clientID, reason: .missing) }
        if draft.secretRequired, draft.clientSecret.isEmpty { return McpProblem(field: .clientSecret, reason: .missing) }
        for (field, value) in [(McpProblem.Field.issuer, draft.issuer), (.tokenEndpoint, draft.tokenEndpoint)] {
          let value = value.trimmingCharacters(in: .whitespaces)
          if !value.isEmpty, WebAddress.url(value) == nil { return McpProblem(field: field, reason: .invalid) }
        }
      }
    }
    var seen: Set<String> = []
    for variable in draft.variables {
      let name = variable.name.trimmingCharacters(in: .whitespaces)
      if name.wholeMatch(of: /[^\s=:]+/) == nil { return McpProblem(field: .variable(variable.id), reason: .name) }
      if !seen.insert(draft.isHTTP ? name.lowercased() : name).inserted {
        return McpProblem(field: .variable(variable.id), reason: .duplicate)
      }
      if variable.value.isEmpty, variable.sensitive, !variable.keepsSavedValue {
        return McpProblem(field: .variable(variable.id), reason: .value)
      }
    }
    return nil
  }

  private static func json(_ variable: McpDraft.Variable, server: String) -> JSON {
    let name = variable.name.trimmingCharacters(in: .whitespaces)
    guard let savedAs = variable.savedAs, variable.value.isEmpty else {
      return ["name": .string(name), "value": .string(variable.value), "sensitive": .bool(variable.sensitive)]
    }
    var json: JSON = ["name": .string(name), "value": "", "sensitive": true, "valueRedacted": true]
    if savedAs != name { json = json.with("storedAs", ["server": .string(server), "variable": .string(savedAs)]) }
    return json
  }

  private static func oauth(_ draft: McpDraft) -> JSON? {
    let clientID = draft.clientID.trimmingCharacters(in: .whitespaces)
    guard draft.manualClient, !clientID.isEmpty else { return nil }
    var oauth: JSON = ["clientId": .string(clientID)]
    let issuer = draft.issuer.trimmingCharacters(in: .whitespaces)
    let endpoint = draft.tokenEndpoint.trimmingCharacters(in: .whitespaces)
    if !issuer.isEmpty { oauth = oauth.with("issuer", .string(issuer)) }
    if !endpoint.isEmpty { oauth = oauth.with("tokenEndpoint", .string(endpoint)) }
    if !draft.clientSecret.isEmpty {
      oauth = oauth.with("clientSecret", ["value": .string(draft.clientSecret), "sensitive": true])
    } else if draft.secretSaved {
      oauth = oauth.with("clientSecret", ["value": "", "sensitive": true, "valueRedacted": true])
    }
    return oauth
  }

  static func config(_ draft: McpDraft, enabled: Bool = true) -> JSON {
    let server = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let variables = JSON.array(draft.variables.map { json($0, server: server) })
    var transport: JSON
    if draft.isHTTP {
      transport = ["type": "http", "url": .string(draft.url.trimmingCharacters(in: .whitespacesAndNewlines)), "headers": variables]
      transport = transport.with("oauth", oauth(draft))
    } else {
      // Arguments nobody edited are kept as they are, empty ones too.
      let args = draft.savedArgs == draft.args ? draft.args : draft.args.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
      transport = [
        "type": "stdio", "command": .string(draft.command.trimmingCharacters(in: .whitespacesAndNewlines)),
        "args": .array(args.map(JSON.string)), "env": variables,
      ]
    }
    return ["enabled": .bool(enabled), "transport": transport]
  }

  struct Save: Equatable {
    /// Sent first when the server's address changes, so its old sign-in doesn't stay behind.
    var signOut: JSON?
    var patch: JSON
  }

  static func save(
    _ draft: McpDraft, previous: JSON?, projectID: String?, enabled: Bool = true, canSetStartup: Bool = true
  ) -> Save {
    let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let config = config(draft, enabled: previous?["enabled"]?.bool ?? enabled)
    let setsStartup = canSetStartup && !draft.isHTTP && draft.eager != draft.openedEager
    var signOut: JSON?
    if let old = previous?["transport"], old["type"]?.string == "http",
      config["transport"]?["type"]?.string != "http" || config["transport"]?["url"] != old["url"]
    {
      signOut = ["server": .string(name)]
      if let projectID { signOut = signOut?.with("removingFrom", .string(projectID)) }
    }
    if let projectID {
      let server = setsStartup ? config.with("eager", .bool(draft.eager)) : config
      return Save(signOut: signOut, patch: projectPatch(name, server, project: projectID))
    }
    var patch: JSON = ["mcpServers": [name: config]]
    if setsStartup { patch = patch.with("setMcpServerEager", ["name": .string(name), "eager": .bool(draft.eager)]) }
    return Save(signOut: signOut, patch: patch)
  }

  static func projectPatch(_ name: String, _ server: JSON, project: String) -> JSON {
    ["setProjectMcpServer": ["projectId": .string(project), "name": .string(name), "server": server]]
  }

  /// A project's own servers: the entries that say how to reach one.
  static func projectConfigs(_ settings: JSON?, project: String) -> [String: JSON] {
    (settings?["projectSettingsOverrides"]?[project]?["mcpServers"]?.object ?? [:]).filter { $0.value["transport"] != nil }
  }

  static func startsEagerly(_ settings: JSON?, project: String?, name: String) -> Bool {
    if let project, let own = projectConfigs(settings, project: project)[name], let eager = own["eager"]?.bool { return eager }
    return (settings?["eagerMcpServers"]?.array ?? []).contains(.string(name))
  }

  /// Turning an environment server on or off in one project. Matching the environment again drops the choice.
  static func projectSwitch(_ settings: JSON?, project: String, name: String, on: Bool) -> JSON {
    let entry = settings?["projectSettingsOverrides"]?[project]?["mcpServers"]?[name]
    if let entry, entry["transport"] != nil { return projectPatch(name, entry.with("enabled", .bool(on)), project: project) }
    let environment = settings?["mcpServers"]?[name]?["enabled"]?.bool ?? true
    return on == environment
      ? ["removeProjectMcpServer": ["projectId": .string(project), "name": .string(name)]]
      : projectPatch(name, ["enabled": .bool(on)], project: project)
  }

  /// Removing an HTTP server signs out of it first.
  static func removal(_ name: String, transport: JSON?, project: String?) -> Save {
    let signOut: JSON? =
      transport?["type"]?.string == "http" ? ["server": .string(name), "removingFrom": project.map(JSON.string) ?? .null] : nil
    let patch: JSON =
      project.map { ["removeProjectMcpServer": ["projectId": .string($0), "name": .string(name)]] }
      ?? ["mcpServers": [name: .null]]
    return Save(signOut: signOut, patch: patch)
  }

  static func removalNote(transport: JSON?) -> String {
    transport?["type"]?.string == "http"
      ? "T3 Code signs out unless another configuration uses this sign-in." : "Agents stop getting it from T3 Code."
  }

  static func isT3Server(_ settings: JSON?, _ name: String) -> Bool {
    if settings?["mcpServers"]?[name] != nil { return true }
    return (settings?["projectSettingsOverrides"]?.object ?? [:]).values.contains { $0["mcpServers"]?[name]?["transport"] != nil }
  }

  static func isAgentServerOff(_ settings: JSON?, _ name: String) -> Bool {
    (settings?["disabledAgentMcpServers"]?.array ?? []).contains(.string(name)) && !isT3Server(settings, name)
  }

  // MARK: Names

  private static func nameBase(_ name: String) -> String {
    var base = name.lowercased().replacing(/[^a-z0-9_-]+/, with: "-")
    base = String(base.drop { !("a"..."z").contains($0) })
    while base.hasSuffix("-") { base.removeLast() }
    base = String(base.prefix(48))
    return base.isEmpty ? "server" : base
  }

  private static func numbered(_ base: String, _ suffix: Int) -> String {
    "\(base.prefix(48 - String(suffix).count - 1))-\(suffix)"
  }

  static func suggestedName(_ name: String, taken: Set<String>) -> String {
    let base = nameBase(name)
    func isFree(_ candidate: String) -> Bool { !taken.contains(candidate) && !reserved.contains(candidate) }
    if isFree(base) { return base }
    var suffix = 2
    while !isFree(numbered(base, suffix)) { suffix += 1 }
    return numbered(base, suffix)
  }

  static func isSuggestedName(_ name: String, _ candidate: String) -> Bool {
    guard !reserved.contains(candidate) else { return false }
    let base = nameBase(name)
    if candidate == base { return true }
    guard let match = candidate.firstMatch(of: /-(\d+)$/), let suffix = Int(match.1), suffix >= 2 else { return false }
    return candidate == numbered(base, suffix)
  }

  /// Whether a server found in an agent's own settings is one T3 Code already has.
  static func isInT3(name: String, transport: JSON?, configs: [String: JSON]) -> Bool {
    guard let transport else { return false }
    return configs.contains { own, config in
      guard isSuggestedName(name, own), let saved = config["transport"] else { return false }
      return sameAddress(transport, saved) && sameVariables(transport, saved)
    }
  }

  private static func sameAddress(_ found: JSON, _ saved: JSON) -> Bool {
    if found["type"] != saved["type"] { return false }
    if found["type"]?.string == "http" { return found["url"] == saved["url"] }
    return found["command"] == saved["command"] && found["args"] == saved["args"]
  }

  private static func sameVariables(_ found: JSON, _ saved: JSON) -> Bool {
    let isHTTP = found["type"]?.string == "http"
    let theirs = found[isHTTP ? "headers" : "env"]?.array ?? []
    var remaining = saved[isHTTP ? "headers" : "env"]?.array ?? []
    guard remaining.count == theirs.count else { return false }
    func key(_ variable: JSON) -> String {
      let name = variable["name"]?.string ?? ""
      return isHTTP ? name.lowercased() : name
    }
    let ordered = theirs.filter { $0["sensitive"]?.bool != true } + theirs.filter { $0["sensitive"]?.bool == true }
    return ordered.allSatisfy { variable in
      guard let match = remaining.firstIndex(where: {
        key($0) == key(variable) && (variable["sensitive"]?.bool == true || $0["value"] == variable["value"])
      }) else { return false }
      remaining.remove(at: match)
      return true
    }
  }

  // MARK: Sign-in states

  enum Group: String, CaseIterable {
    case signedIn = "Signed in"
    case needsSignIn = "Needs sign-in"
    case other = "Other servers"
  }

  private static func unavailable(_ server: JSON) -> String? {
    let reason = server["unavailable"]?.string
    return reason == "labs-off" ? nil : reason
  }

  static func group(_ server: JSON) -> Group {
    if server["signIn"]?.string == "signed-in" { return .signedIn }
    return server["signIn"]?.string == "signed-out" && unavailable(server) == nil ? .needsSignIn : .other
  }

  static func offersSignIn(_ server: JSON) -> Bool { server["signIn"]?.string == "signed-out" && server["unavailable"] == nil }

  /// The word beside a server and the sentence under it.
  static func note(_ server: JSON?, config: JSON?, inProject: Bool) -> (label: String, detail: String)? {
    guard let server else { return nil }
    let signIn = server["signIn"]?.string
    if signIn == "signed-in" {
      return switch unavailable(server) {
      case "turned-off": ("Turned off", "Turned off in settings. T3 Code still holds its sign-in.")
      case "runs-locally": ("Local", "Runs on this machine. T3 Code still holds its sign-in.")
      case "insecure-address":
        ("Plain HTTP", "Plain HTTP to another machine; T3 Code won't send it a sign-in. T3 Code still holds its sign-in.")
      default: nil
      }
    }
    if group(server) == .needsSignIn { return nil }
    let who = inProject ? "Every agent in this project gets it." : "Every agent gets it."
    switch unavailable(server) {
    case "turned-off": return ("Turned off", "Turned off in settings.")
    case "runs-locally": return ("Local", "Runs on this machine.")
    case "insecure-address": return ("Plain HTTP", "Plain HTTP to another machine; T3 Code won't send it a sign-in.")
    default:
      if signIn == "unreachable" {
        return server["unreachableReason"]?.string == "untrusted-certificate"
          ? ("Untrusted certificate", "T3 Code couldn't verify the MCP server's TLS certificate when checking for sign-in. If you use a private CA, set NODE_EXTRA_CA_CERTS to its PEM file and restart the T3 Code server.")
          : ("Unreachable", "Couldn't reach it to check for a sign-in.")
      }
      guard signIn == "no-sign-in" else { return nil }
      return config?["transport"]?["headers"]?.array?.isEmpty == false
        ? ("Uses headers", "Uses the headers set here. \(who)") : ("No sign-in", "Needs no sign-in. \(who)")
    }
  }

  static func gatewayOffText(enabled: Bool, servers: [JSON]) -> String? {
    guard !enabled else { return nil }
    let off = servers.filter { $0["unavailable"]?.string == "labs-off" }
    let signedIn = off.contains { $0["signIn"]?.string == "signed-in" }
    let signedOut = off.contains { $0["signIn"]?.string == "signed-out" }
    return switch (signedIn, signedOut) {
    case (true, true): "The MCP gateway is off, so you can't sign in here and agents don't use these sign-ins."
    case (false, true): "The MCP gateway is off, so you can't sign in here."
    case (true, false): "The MCP gateway is off, so agents don't use these sign-ins."
    default: nil
    }
  }
}

enum Skills {
  static func isOff(_ settings: JSON?, project: String?, name: String) -> Bool {
    if let project, let choice = (settings?["projectSettingsOverrides"]?[project]?["disabledSkills"]?.object ?? [:])
      .first(where: { $0.key.lowercased() == name.lowercased() })?.value.bool
    {
      return choice
    }
    return (settings?["disabledSkills"]?.array ?? []).contains { $0.string?.lowercased() == name.lowercased() }
  }

  /// The write that turns a skill on or off, for every project or for one.
  static func patch(_ settings: JSON?, project: String?, name: String, on: Bool) -> JSON {
    let global = (settings?["disabledSkills"]?.array ?? []).compactMap(\.string)
    guard let project else {
      let others = global.filter { $0.lowercased() != name.lowercased() }
      return ["disabledSkills": .array((on ? others : others + [name]).map(JSON.string))]
    }
    // A project's overrides are replaced as a set, so the other ones go along.
    var overrides = settings?["projectSettingsOverrides"]?[project] ?? [:]
    var choices = (overrides["disabledSkills"]?.object ?? [:]).filter { $0.key.lowercased() != name.lowercased() }
    if global.contains(where: { $0.lowercased() == name.lowercased() }) == on { choices[name] = .bool(!on) }
    overrides = overrides.with("disabledSkills", choices.isEmpty ? nil : .object(choices))
    return ["projectSettingsOverrides": [project: overrides.object?.isEmpty == false ? overrides : .null]]
  }
}
