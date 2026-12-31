import Foundation
import T3Kit

/// A setting a provider keeps in its config.
struct Field: Identifiable {
  enum Kind: Equatable {
    case text, password
    /// A list, typed one per line.
    case lines
    /// Values and their labels; the first is the default and is left out of the config.
    case choice([Choice])
  }
  struct Choice: Equatable {
    let value: String
    let label: String
  }

  let key: String
  let title: String
  var note: String?
  var placeholder = ""
  var kind = Kind.text
  var pattern: String?
  /// Keeps an empty value instead of dropping the key.
  var keepsEmpty = false
  /// Shown only while another field has one of these values.
  var shownWhen: (key: String, values: [String])?
  var id: String { key }

  static func command(_ binary: String, keepsEmpty: Bool = false) -> Field {
    Field(key: "binaryPath", title: "Command", note: "Program to run, as a name or a full path.", placeholder: binary, keepsEmpty: keepsEmpty)
  }
}

/// A key a provider takes instead of a sign-in, kept as a secret environment variable.
struct SignInKey {
  let name: String
  let title: String
  let placeholder: String
  var note: String?
}

/// What this app knows about a kind of agent. Ones it doesn't know are listed and left as they are.
struct Driver: Identifiable {
  let id: String
  let label: String
  var featured = true
  var badge: String?
  var fields: [Field] = []
  var signInKey: SignInKey?
  var hasDefaultInstance = true
  var installCommand: String?
  var modelPlaceholder = "model-slug"

  static let all: [Driver] = [
    Driver(
      id: "codex", label: "Codex",
      fields: [
        .command("codex"),
        Field(key: "homePath", title: "Config folder", note: "Where Codex keeps its settings, sign-in and sessions. Sets CODEX_HOME.", placeholder: "~/.codex"),
        Field(key: "shadowHomePath", title: "Account folder", note: "Separate sign-in for a second account.", placeholder: "Optional"),
        Field(key: "launchArgs", title: "Launch arguments", note: "Extra arguments for codex app-server."),
      ], modelPlaceholder: "gpt-6.7-codex-ultra-preview"),
    Driver(
      id: "claudeAgent", label: "Claude",
      fields: [
        .command("claude"),
        Field(key: "homePath", title: "Config folder", note: "Where Claude keeps its settings, sign-in and sessions. Sets CLAUDE_CONFIG_DIR.", placeholder: "~/.claude"),
        Field(key: "autoCompactWindow", title: "Auto-compact after", note: "From 100,000 to 1,000,000 tokens.", placeholder: "e.g. 300000", pattern: #"^(?:|[1-9]\d{5}|1000000)$"#),
        Field(
          key: "idleCompaction", title: "Compact idle threads", note: "For idle threads over 200,000 tokens.",
          kind: .choice([
            .init(value: "default", label: "Use default"), .init(value: "onReturn", label: "When you return"),
            .init(value: "beforeCacheExpires", label: "Before the cache expires (beta)"), .init(value: "off", label: "Never"),
          ])),
        Field(key: "launchArgs", title: "Launch arguments", note: "Extra arguments for claude.", placeholder: "e.g. --chrome"),
      ], modelPlaceholder: "claude-sonnet-5"),
    Driver(
      id: "cursor", label: "Grok Build",
      signInKey: SignInKey(name: "CURSOR_API_KEY", title: "API key", placeholder: "Paste API key", note: "Sign in, or use an API key."),
      modelPlaceholder: "claude-sonnet-4-6"),
    Driver(id: "fx", label: "fx", featured: false, fields: [.command("fx")]),
    Driver(
      id: "opencode", label: "OpenCode",
      fields: [
        .command("opencode"),
        Field(key: "serverUrl", title: "Server URL", note: "Leave empty and T3 Code starts one.", placeholder: "http://127.0.0.1:4096"),
        Field(key: "serverPassword", title: "Server password", note: "Only if that server asks for one.", placeholder: "Optional", kind: .password),
      ], modelPlaceholder: "openai/gpt-5"),
    Driver(
      id: "githubCopilot", label: "GitHub Copilot", fields: [.command("copilot")],
      signInKey: SignInKey(name: "COPILOT_GITHUB_TOKEN", title: "GitHub token", placeholder: "Paste token"),
      modelPlaceholder: "claude-sonnet-5.6"),
    Driver(
      id: "antigravity", label: "Antigravity",
      fields: [
        Field(
          key: "authMethod", title: "Sign-in method", note: "API key and Agent Platform charge per use.",
          kind: .choice([
            .init(value: "oauth-personal", label: "Google account"), .init(value: "oauth-business", label: "Gemini Enterprise"),
            .init(value: "gemini-api-key", label: "Gemini API key"), .init(value: "agent-platform", label: "Agent Platform (Vertex AI)"),
          ])),
        Field(key: "apiKey", title: "API key", note: "Gemini or Vertex AI express key.", placeholder: "Optional", kind: .password, shownWhen: ("authMethod", ["gemini-api-key", "agent-platform"])),
        Field(key: "gcpProject", title: "Google Cloud project", note: "The project's ID, not its name.", placeholder: "my-project-id", shownWhen: ("authMethod", ["oauth-business", "agent-platform"])),
        Field(key: "gcpLocation", title: "Google Cloud region", note: "Needed together with the project.", placeholder: "us-central1", shownWhen: ("authMethod", ["oauth-business", "agent-platform"])),
        .command("Automatic", keepsEmpty: true),
      ]),
    Driver(
      id: "kiro", label: "Kiro", featured: false, badge: "Early Access", fields: [.command("kiro-cli")],
      signInKey: SignInKey(name: "KIRO_API_KEY", title: "API key", placeholder: "Paste API key", note: "Needs Kiro Pro or higher.")),
    Driver(id: "muse", label: "Muse Code", fields: [.command("muse")]),
    Driver(
      id: "pi", label: "Pi",
      fields: [.command("pi"), Field(key: "launchArgs", title: "Launch arguments", note: "Extra arguments for pi --mode rpc.")],
      installCommand: "npm install -g --ignore-scripts @earendil-works/pi-coding-agent", modelPlaceholder: "anthropic/claude-sonnet-5"),
    Driver(
      id: "acpRegistry", label: "ACP Registry",
      fields: [
        Field(key: "source", title: "Agent source", kind: .choice([.init(value: "registry", label: "ACP Registry"), .init(value: "local", label: "Local command")])),
        Field(key: "agentId", title: "Agent ID", note: "From the ACP Registry, such as devin.", placeholder: "devin", keepsEmpty: true, shownWhen: ("source", ["registry"])),
        Field(key: "commandPath", title: "Command", note: "Runs instead of the registry's program.", placeholder: "Registry default"),
        Field(key: "authMethodId", title: "Sign-in method", note: "ID of a sign-in method the agent offers.", placeholder: "Automatic", shownWhen: ("source", ["registry"])),
      ], hasDefaultInstance: false),
  ]

  static func named(_ id: String) -> Driver? { all.first { $0.id == id } }

  /// Antigravity's models come from its own account only.
  static func takesCustomModels(_ driver: String) -> Bool { driver != "antigravity" }

  /// The fields that apply to a config, in order.
  func fields(for config: JSON?) -> [Field] {
    let shown = fields.filter { field in
      guard let rule = field.shownWhen else { return true }
      return rule.values.contains(value(of: rule.key, in: config))
    }
    // A local command has no registry program to run instead of.
    guard id == "acpRegistry", value(of: "source", in: config) == "local" else { return shown }
    return shown.map { field in
      field.key == "commandPath" ? Field(key: field.key, title: "Command", placeholder: "e.g. dsh") : field
    } + [Field(key: "commandArgs", title: "Arguments", note: "One per line.", kind: .lines)]
  }

  /// A field's value, or what it stands for when the config has none.
  func value(of key: String, in config: JSON?) -> String {
    if let value = config?[key]?.string { return value }
    if case .choice(let choices) = fields.first(where: { $0.key == key })?.kind { return choices.first?.value ?? "" }
    return ""
  }

  /// The config with one field changed. Nil when the value may not be stored.
  static func config(_ config: JSON?, setting field: Field, to value: String) -> JSON? {
    if let pattern = field.pattern, value.wholeMatch(of: try! Regex(pattern)) == nil { return nil }
    var fields = config?.object ?? [:]
    let isDefault = if case .choice(let choices) = field.kind { value == choices.first?.value } else { false }
    let isEmpty = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    fields[field.key] = isDefault || (isEmpty && !field.keepsEmpty) ? nil : .string(value)
    return .object(fields)
  }
}
