import Foundation
import T3Kit

/// Where a sign-in stands, as the machine streams it.
struct SignIn: Equatable {
  struct Method: Equatable, Identifiable {
    var id: String
    var name: String
    var note: String?
    var accountEmail: String?
    var canRemove = false
  }

  struct CredentialField: Equatable, Identifiable {
    var name: String
    var label: String
    var secret: Bool
    var id: String { name }
  }

  /// What the person has to do next.
  enum Step: Equatable {
    case browser(id: String, url: URL?, requiresConsent: Bool, acceptsCallback: Bool, takesCode: Bool)
    case deviceCode(id: String, url: URL?, code: String)
    case terminal(id: String, output: String)
    case credentials(id: String, fields: [CredentialField])
    case plaintextStorage(id: String)
  }

  var phase = "idle"
  var flowID: String?
  var url: URL?
  /// The machine sent an address that isn't a web page, which is never opened.
  var hasRefusedURL = false
  var message: String?
  var methods: [Method]?
  var step: Step?

  init() {}

  init(_ json: JSON) {
    phase = json["phase"]?.string ?? "idle"
    flowID = json["flowId"]?.string
    message = json["message"]?.string
    url = WebAddress.url(json["authorizationUrl"]?.string)
    hasRefusedURL = json["authorizationUrl"]?.string != nil && url == nil
    // Methods of a kind this version doesn't know are left out.
    methods = json["methods"]?.array.map { list in
      list.compactMap { method in
        guard let id = method["id"]?.string, let name = method["name"]?.string,
          ["agent", "terminal", "credentials"].contains(method["type"]?.string ?? "")
        else { return nil }
        return Method(
          id: id, name: name, note: method["description"]?.string, accountEmail: method["accountEmail"]?.string,
          canRemove: method["canRemove"]?.bool == true)
      }
    }
    step = Self.step(json["interaction"])
    let address = json["interaction"]?["url"]?.string
    if address != nil, WebAddress.url(address) == nil { hasRefusedURL = true }
  }

  private static func step(_ json: JSON?) -> Step? {
    guard let json, let id = json["id"]?.string else { return nil }
    switch json["type"]?.string {
    case "browser":
      return .browser(
        id: id, url: WebAddress.url(json["url"]?.string), requiresConsent: json["requiresConsent"]?.bool == true,
        acceptsCallback: json["acceptsCallback"]?.bool == true, takesCode: json["callbackKind"]?.string == "code")
    case "deviceCode": return .deviceCode(id: id, url: WebAddress.url(json["url"]?.string), code: json["userCode"]?.string ?? "")
    case "terminal": return .terminal(id: id, output: Self.plain(json["output"]?.string ?? ""))
    case "credentials":
      let fields = (json["fields"]?.array ?? []).compactMap { field in
        field["name"]?.string.map { name in
          CredentialField(name: name, label: field["label"]?.string ?? name, secret: field["secret"]?.bool != false)
        }
      }
      return .credentials(id: id, fields: fields)
    case "plaintextStorage": return .plaintextStorage(id: id)
    default: return nil
    }
  }

  /// Terminal output without its colour and cursor codes.
  static func plain(_ output: String) -> String {
    output
      .replacing(/\u{1B}(\[[0-?]*[ -\/]*[@-~]|\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\)|[@-Z\\-_])/, with: "")
      .replacing("\r\n", with: "\n").replacing("\r", with: "\n")
  }

  var isActive: Bool { ["starting", "waiting", "verifying"].contains(phase) }

  static func isSignedIn(_ provider: Provider, _ signIn: SignIn?) -> Bool {
    provider.authStatus == "authenticated" || (provider.authStatus == "unknown" && signIn?.phase == "succeeded")
  }

  static func signsInOutside(_ provider: Provider, _ signIn: SignIn?) -> Bool {
    signIn?.isActive != true && !isSignedIn(provider, signIn)
      && (provider.json["setup"]?["canAuthenticate"]?.bool == false
        || (provider.driver == "acpRegistry" && signIn?.methods?.isEmpty == true))
  }

  static func usesCredentials(_ provider: Provider) -> Bool {
    provider.driver == "antigravity" && (provider.authType == "gemini-api-key" || provider.authType == "agent-platform")
  }

  static func status(_ provider: Provider, name: String, _ signIn: SignIn?) -> String {
    let program = provider.driver == "acpRegistry" ? name : Driver.named(provider.driver)?.label ?? provider.driver
    if isSignedIn(provider, signIn) { return "Signed in." }
    if !provider.enabled { return "Turn on \(name) to sign in." }
    if Status.isCheckPending(provider) { return "Checking \(name)…" }
    if provider.driver == "acpRegistry", signIn?.methods == nil, signIn?.isActive != true { return "Checking how to sign in…" }
    if signsInOutside(provider, signIn) {
      return provider.authStatus == "unauthenticated"
        ? "Sign in to \(name) outside T3 Code." : "If \(name) needs an account, sign in outside T3 Code."
    }
    if !provider.installed { return "Install \(program) to sign in." }
    if provider.authStatus == "unknown" { return "T3 Code can't tell whether you're signed in." }
    if usesCredentials(provider) { return "Not connected." }
    return "Sign in to use it here."
  }

  static func signOutNote(_ provider: Provider, machine: String) -> String? {
    guard provider.driver == "githubCopilot" else { return nil }
    return "This also signs out Copilot in the terminal and every other GitHub Copilot provider that uses this login on \(machine)."
  }

  static func signOutBlocked(_ provider: Provider) -> String? {
    guard provider.driver == "githubCopilot", provider.authStatus == "authenticated",
      provider.json["auth"]?["canLogout"]?.bool == false, provider.json["setup"]?["canAuthenticate"]?.bool != false
    else { return nil }
    return "Copilot is using your GitHub CLI login, so you can't sign out here. Use Switch account to give Copilot its own login."
  }
}

/// An install the machine runs for itself.
struct Installation: Equatable {
  var phase = "idle"
  var operationID: String?
  var downloaded = 0.0
  var total: Double?
  var version: String?
  var installedVersion: String?
  var message: String?
  var canRemove = false

  init() {}

  init(_ json: JSON) {
    phase = json["phase"]?.string ?? "idle"
    operationID = json["operationId"]?.string
    downloaded = json["downloadedBytes"]?.number ?? 0
    total = json["totalBytes"]?.number
    version = json["version"]?.string
    installedVersion = json["installedVersion"]?.string
    message = json["message"]?.string
    canRemove = json["canRemove"]?.bool == true
  }

  var isActive: Bool { ["downloading", "extracting", "verifying"].contains(phase) }

  var fraction: Double? {
    guard phase == "downloading", let total, total > 0 else { return nil }
    return min(1, downloaded / total)
  }

  static func megabytes(_ bytes: Double) -> String { (bytes / 1_000_000).formatted(.number.precision(.fractionLength(0))) }

  func progress(_ name: String) -> String? {
    switch phase {
    case "downloading":
      total.map { "Downloading \(Self.megabytes(downloaded)) MB of \(Self.megabytes($0)) MB." }
        ?? "Downloading \(Self.megabytes(downloaded)) MB."
    case "extracting": "Extracting \(name)."
    case "verifying": "Checking \(name)."
    default: nil
    }
  }

  /// What pressing Install would do, said before it does it.
  func note(_ provider: Provider, machine: String) -> String {
    let vendors = ["antigravity": "Google", "claudeAgent": "Anthropic", "codex": "OpenAI"]
    if let vendor = vendors[provider.driver], !provider.installed, provider.json["runtimePaths"] == nil, !canRemove {
      return "Runs \(vendor)'s installer, which may also change your shell profile."
    }
    return total.map { "Downloads \(Int(($0 / 1_000_000).rounded(.up))) MB to \(machine)." } ?? "Installs on \(machine)."
  }

  /// The button that installs, when there is something to install.
  func action(_ provider: Provider, name: String) -> String? {
    guard provider.enabled, provider.canInstall, !isActive, !Status.isCheckPending(provider) || provider.installed else { return nil }
    let isUpdate = installedVersion != nil && version != nil && version != installedVersion
    // Claude and Codex update through their own programs.
    let canReplace = installedVersion != nil && provider.driver != "claudeAgent" && provider.driver != "codex"
    guard !provider.installed || canReplace else { return nil }
    if installedVersion != nil { return isUpdate ? "Update \(name)" : "Reinstall \(name)" }
    return phase == "failed" || phase == "cancelled" ? "Retry Installation" : "Install \(name)"
  }
}
