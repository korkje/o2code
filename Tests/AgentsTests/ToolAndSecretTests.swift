import Foundation
import O2Core
import T3Kit
import Testing

@testable import Agents

/// Cases from T3's mcpServerForm, toolsSettings and secretRequest tests, and its sign-in and banner rules.

private func json(_ text: String) -> JSON { try! JSON.parse(text) }

private let saved = json("""
  {"enabled":false,"transport":{"type":"http","url":"https://tracker.example/mcp",
   "headers":[{"name":"Authorization","value":"","sensitive":true,"valueRedacted":true}],"oauth":{"clientId":"t3"}}}
  """)

@Suite struct McpFormTests {
  @Test func keepsASavedSecretAndMovesItOnARename() {
    var draft = McpDraft(name: "tracker", transport: saved["transport"])
    #expect(Mcp.config(draft, enabled: false) == saved)
    draft.variables[0].name = "X-Api-Key"
    let header = Mcp.config(draft)["transport"]?["headers"]?.array?.first
    #expect(header?["valueRedacted"] == true)
    #expect(header?["storedAs"] == json(#"{"server":"tracker","variable":"Authorization"}"#))
  }

  @Test func keepsArgumentsUnlessEdited() {
    let args = ["--label", "", "two\nlines"]
    var draft = McpDraft(name: "notes", transport: [
      "type": "stdio", "command": "notes-mcp", "args": .array(args.map(JSON.string)), "env": [],
    ])
    #expect(Mcp.config(draft)["transport"]?["args"] == .array(args.map(JSON.string)))
    draft.args[0] = " x "
    draft.args += ["last", " "]
    #expect(Mcp.config(draft)["transport"]?["args"] == [" x ", "two\nlines", "last"])
  }

  @Test func savesARegisteredClientKeepingItsSecret() {
    let config = json("""
      {"enabled":true,"transport":{"type":"http","url":"https://mail.example/mcp","headers":[],
       "oauth":{"clientId":"123","clientSecret":{"value":"","sensitive":true,"valueRedacted":true}}}}
      """)
    var draft = McpDraft(name: "mail", transport: config["transport"])
    #expect(Mcp.config(draft) == config)
    draft.manualClient = false
    #expect(Mcp.config(draft)["transport"]?["oauth"] == nil)
  }

  @Test func asksForAValueAnImportLeftBehind() {
    let draft = McpDraft(name: "tracker", transport: json(
      #"{"type":"http","url":"https://tracker.example/mcp","headers":[{"name":"Authorization","value":"","sensitive":true}]}"#))
    #expect(Mcp.problem(draft, taken: [])?.reason == .value)
  }

  @Test func acceptsAnAddressFromAVariable() {
    var draft = McpDraft(name: "tracker", transport: ["type": "http", "url": "${MCP_URL:-https://tracker.example/mcp}", "headers": []])
    #expect(Mcp.problem(draft, taken: []) == nil)
    draft.url = "https://mcp.${MCP_DOMAIN}:${MCP_PORT}/mcp"
    #expect(Mcp.problem(draft, taken: []) == nil)
    draft.url = "https://mcp.1${MCP_DOMAIN}:8${MCP_PORT}/mcp"
    #expect(Mcp.problem(draft, taken: []) == nil)
    draft.url = "tracker.example/mcp?token=${MCP_TOKEN}"
    #expect(Mcp.problem(draft, taken: []) == McpProblem(field: .url, reason: .invalid))
    draft.url = "https://tracker.example/mcp"
    draft.manualClient = true
    draft.clientID = "t3"
    draft.issuer = "ftp://issuer.example"
    #expect(Mcp.problem(draft, taken: []) == McpProblem(field: .issuer, reason: .invalid))
  }

  @Test func refusesTakenAndReservedNames() {
    var draft = McpDraft(name: "tracker", transport: ["type": "stdio", "command": "x", "args": [], "env": []])
    #expect(Mcp.problem(draft, taken: ["tracker"])?.reason == .taken)
    draft.name = "t3-code"
    #expect(Mcp.problem(draft, taken: [])?.reason == .invalid)
  }

  @Test func signsOutBeforeMovingAServer() {
    var draft = McpDraft(name: "tracker", transport: saved["transport"])
    #expect(Mcp.save(draft, previous: saved, projectID: nil).signOut == nil)
    draft.url = "https://new.example/mcp"
    #expect(Mcp.save(draft, previous: saved, projectID: nil).signOut == ["server": "tracker"])
    #expect(Mcp.save(draft, previous: saved, projectID: "p").signOut == ["server": "tracker", "removingFrom": "p"])
  }

  @Test func savesHowACommandServerStarts() {
    let config = json(#"{"enabled":true,"transport":{"type":"stdio","command":"files-mcp","args":[],"env":[]}}"#)
    let settings: JSON = [
      "eagerMcpServers": ["files"],
      "projectSettingsOverrides": ["project": ["mcpServers": ["files": config.with("eager", false)]]],
    ]
    var draft = McpDraft(name: "files", transport: config["transport"])
    draft.eager = Mcp.startsEagerly(settings, project: nil, name: "files")
    draft.openedEager = draft.eager
    #expect(draft.eager)
    draft.eager = false
    #expect(Mcp.save(draft, previous: config, projectID: nil).patch == [
      "mcpServers": ["files": config], "setMcpServerEager": ["name": "files", "eager": false],
    ])
    #expect(Mcp.save(draft, previous: config, projectID: nil, canSetStartup: false).patch == ["mcpServers": ["files": config]])
    #expect(!Mcp.startsEagerly(settings, project: "project", name: "files"))
    draft.eager = true
    draft.openedEager = false
    #expect(Mcp.save(draft, previous: config, projectID: "project").patch
      == Mcp.projectPatch("files", config.with("eager", true), project: "project"))
  }

  @Test func removalSignsOutHTTPServers() {
    let http = Mcp.removal("tracker", transport: saved["transport"], project: nil)
    #expect(http.signOut == ["server": "tracker", "removingFrom": .null])
    #expect(http.patch == ["mcpServers": ["tracker": .null]])
    #expect(Mcp.removal("notes", transport: ["type": "stdio"], project: "p").signOut == nil)
  }

  @Test func projectSwitchDropsItselfWhenItMatchesTheEnvironment() {
    let settings: JSON = ["mcpServers": ["a": ["enabled": true]]]
    #expect(Mcp.projectSwitch(settings, project: "p", name: "a", on: false) == Mcp.projectPatch("a", ["enabled": false], project: "p"))
    #expect(Mcp.projectSwitch(settings, project: "p", name: "a", on: true)["removeProjectMcpServer"] != nil)
  }
}

@Suite struct ImportTests {
  @Test func recognizesTheNumberedNameAnImportPicks() {
    let transport: JSON = ["type": "http", "url": "https://tracker.example/mcp", "headers": []]
    for (name, taken) in [(String(repeating: "a", count: 60), Set([String(repeating: "a", count: 48)])), ("t3-code", ["t3-code-2"])] {
      let imported = Mcp.suggestedName(name, taken: taken)
      #expect(Mcp.isInT3(name: name, transport: transport, configs: [imported: ["transport": transport]]))
      let other = transport.with("url", "https://other.example/mcp")
      #expect(!Mcp.isInT3(name: name, transport: transport, configs: [imported: ["transport": other]]))
    }
  }

  @Test func pairsEachVariableOnce() {
    func v(_ name: String, _ value: String, _ sensitive: Bool = false) -> JSON {
      ["name": .string(name), "value": .string(value), "sensitive": .bool(sensitive)]
    }
    func http(_ headers: [JSON]) -> JSON { ["type": "http", "url": "https://tracker.example/mcp", "headers": .array(headers)] }
    func stdio(_ env: [JSON]) -> JSON { ["type": "stdio", "command": "node", "args": [], "env": .array(env)] }
    let cases: [(JSON, JSON, Bool)] = [
      (http([v("Authorization", "", true), v("X-Key", "${KEY}")]), http([v("authorization", "", true), v("x-key", "${KEY}")]), true),
      (http([v("X-Key", "${KEY}")]), http([v("x-key", "${OTHER}")]), false),
      (http([v("X", "one"), v("x", "one")]), http([v("x", "one"), v("X", "two")]), false),
      (http([v("X", "", true), v("x", "two")]), http([v("X", "one"), v("x", "two")]), true),
      (stdio([v("API_KEY", "${API_KEY}")]), stdio([v("api_key", "${API_KEY}")]), false),
    ]
    for (found, own, expected) in cases {
      #expect(Mcp.isInT3(name: "s", transport: found, configs: ["s": ["transport": own]]) == expected)
    }
  }

  @Test func groupsAndNotes() {
    #expect(Mcp.group(["signIn": "signed-out"]) == .needsSignIn)
    #expect(Mcp.group(["signIn": "signed-out", "unavailable": "turned-off"]) == .other)
    #expect(Mcp.note(["signIn": "no-sign-in"], config: nil, inProject: false)?.label == "No sign-in")
    #expect(Mcp.note(["signIn": "signed-in"], config: nil, inProject: false) == nil)
    #expect(Mcp.gatewayOffText(enabled: false, servers: [["signIn": "signed-out", "unavailable": "labs-off"]])
      == "The MCP gateway is off, so you can't sign in here.")
  }

  @Test func skillsSwitchForAllOrOneProject() {
    let settings: JSON = [
      "disabledSkills": ["Deploy"], "projectSettingsOverrides": ["p": ["worktree": true]],
    ]
    #expect(Skills.isOff(settings, project: nil, name: "deploy"))
    #expect(Skills.patch(settings, project: nil, name: "deploy", on: true) == ["disabledSkills": []])
    #expect(Skills.patch(settings, project: "p", name: "deploy", on: true)
      == ["projectSettingsOverrides": ["p": ["worktree": true, "disabledSkills": ["deploy": false]]]])
    #expect(Skills.patch([:], project: "p", name: "x", on: true) == ["projectSettingsOverrides": ["p": .null]])
  }
}

private func request(_ extra: JSON = [:]) -> SecretRequest {
  let base: JSON = [
    "type": "secret_request", "id": "item", "threadId": "thread", "label": "Token", "reason": "", "secretStatus": "pending",
  ]
  return SecretRequest(base.patched(set: extra, reset: nil))!
}

private let login: JSON = [
  "delivery": "file",
  "fields": [
    ["name": "email", "label": "Email", "secret": false], ["name": "password", "label": "Password"],
    ["name": "host", "label": "Host", "optional": true],
  ],
]

@Suite struct SecretRequestTests {
  @Test func neverOffersTheFormForAnInheritedRequest() {
    let inherited = SecretRequest(
      ["type": "secret_request", "id": "item", "secretStatus": "pending"], inherited: true)
    #expect(inherited?.outcome == "Waiting for an answer in the original thread")
    #expect(request(["secretStatus": "saved"]).outcome == "Saved securely and kept private")
    #expect(request().outcome == nil)
  }

  @Test func aPastedKeyFillsTheFirstEmptySecret() {
    #expect(request().emptySecret([:]) == "" && request().emptySecret(["": "t"]) == nil)
    #expect(request(login).emptySecret(["password": " "]) == "password" && request(login).emptySecret(["password": "t"]) == "host")
  }

  @Test func aPastedKeyGoesToTheLatestRequestOfItsThread() {
    let takers = SecretTakers()
    let (here, there) = (Ref(server: "s", id: "here"), Ref(server: "s", id: "there"))
    var got: [String] = []
    let (first, second, other) = (UUID(), UUID(), UUID())
    takers.add(first, thread: here) { _ in got.append("first"); return true }
    takers.add(second, thread: here) { _ in got.append("second"); return got.count < 3 }
    takers.add(other, thread: there) { _ in got.append("other"); return true }
    #expect(takers.take("k", in: here) && got == ["second"])
    got = ["", ""]
    #expect(takers.take("k", in: here) && got == ["", "", "second", "first"])
    takers.remove(other)
    #expect(!takers.take("k", in: there))
  }

  @Test func answersWithTheTrimmedSecret() {
    #expect(request().answer(["": " t "])?["answer"] == ["type": "save", "secret": "t"])
    #expect(request().answer(["": " "]) == nil)
  }

  @Test func answersFieldsOnceEveryRequiredOneHasAValue() {
    let fields = request(login)
    #expect(fields.answer(["email": "a@example.com ", "password": "pw"])?["answer"]
      == ["type": "save", "values": ["email": "a@example.com", "password": "pw"]])
    #expect(fields.answer(["email": "a@example.com"]) == nil)
    #expect(fields.inputs.map(\.label) == ["Email", "Password", "Host (optional)"])
    #expect(fields.inputs.map(\.secret) == [false, true, true])
  }

  @Test func doesNotPromiseToHideWhatCommandsCanRead() {
    #expect(request().privacyNote == "Stored securely, never shown to the agent")
    #expect(!request(login).privacyNote.contains("never shown"))
  }

  @Test(arguments: [
    ("Open this link and sign in: https://a.dev/x?s=1. Then paste the code.", "https://a.dev/x?s=1"),
    ("Open [https://a.dev/x?s=1](https://a.dev/x?s=1) and sign in.", "https://a.dev/x?s=1"),
    ("Open **https://a.dev/x?s=1** and sign in.", "https://a.dev/x?s=1"),
    ("Open https://a.dev or https://b.dev.", nil),
    ("Open [https://a.dev](https://b.dev).", nil),
    ("Paste the code the CLI printed.", nil),
  ] as [(String, String?)])
  func findsTheOneLinkInAReason(reason: String, link: String?) {
    #expect(SecretRequest.link(url: nil, reason: reason)?.absoluteString == link)
  }

  @Test func showsOnlyItsOwnWordsOnFailure() {
    let cause: JSON = [["_tag": "Fail", "error": ["_tag": "SecretRequestError", "reason": "already_answered"]]]
    #expect(SecretRequest.failure(ConnectionError.rejected(cause)) == "This secret request was already answered.")
    let echo: JSON = [["_tag": "Die", "defect": "Expected string, got \"made-up\""]]
    #expect(SecretRequest.failure(ConnectionError.rejected(echo)) == "Could not answer the request. Try again.")
  }
}

@Suite struct SavedSecretTests {
  private let settings = json("""
    {"providerInstances":{"codex_work":{"driver":"codex","displayName":"Work","environment":[
       {"name":"KEY","value":"","sensitive":true,"valueRedacted":true},{"name":"URL","value":"x","sensitive":false}]},
      "opencode":{"driver":"opencode","config":{"serverPassword":"••••••"}}},
     "mcpServers":{"tracker":{"enabled":true,"transport":{"type":"http","url":"https://tracker.example/mcp",
       "headers":[{"name":"Authorization","value":"","sensitive":true,"valueRedacted":true}]}}}}
    """)

  @Test func listsNamesAndOwnersOnly() {
    let secrets = Secrets.saved(settings)
    #expect(secrets.map(\.name) == ["KEY", "Server password", "Authorization"])
    #expect(secrets.map(\.owner) == ["Work", "OpenCode", "MCP server tracker"])
  }

  @Test func replacesAndRemovesInPlace() throws {
    let secrets = Secrets.saved(settings)
    let replaced = try #require(Secrets.write(secrets[0], value: "new", settings: settings))
    #expect(replaced.mutation?["instance"]?["environment"]?.array?.first == ["name": "KEY", "value": "new", "sensitive": true])
    let removed = try #require(Secrets.write(secrets[1], value: nil, settings: settings))
    #expect(removed.mutation?["instance"]?["config"] == [:])
    let header = try #require(Secrets.write(secrets[2], value: nil, settings: settings))
    #expect(header.patch["mcpServers"]?["tracker"]?["transport"]?["headers"] == [])
  }

  @Test func secretProvidersGetAReadableID() {
    #expect(Secrets.providerID("My Vault", taken: []) == "my-vault")
    #expect(Secrets.providerID("Личный", taken: ["one-password"]) == "one-password-2")
    #expect(Secrets.providerProblems(name: "My Vault", account: "", editing: false, taken: ["my-vault"])
      == ("A secret provider with this name exists.", "Enter the 1Password account."))
  }
}

@Suite struct SignInTests {
  @Test func dropsWhatItDoesNotKnowAndRefusesOtherAddresses() {
    let state = SignIn(json("""
      {"phase":"waiting","flowId":"f","methods":[{"id":"a","name":"A","type":"agent"},{"id":"b","name":"B","type":"newer"}],
       "interaction":{"type":"browser","id":"i","url":"file:///etc/passwd"}}
      """))
    #expect(state.methods?.map(\.id) == ["a"])
    #expect(state.hasRefusedURL)
    #expect(state.step == .browser(id: "i", url: nil, requiresConsent: false, acceptsCallback: false, takesCode: false))
    #expect(SignIn(["phase": "waiting", "interaction": ["type": "hologram", "id": "i"]]).step == nil)
  }

  @Test func terminalOutputLosesItsCodes() {
    #expect(SignIn.plain("\u{1B}[32mOpen\u{1B}[0m\r\nnext") == "Open\nnext")
  }

  @Test func saysWhatToDo() {
    let out = Provider(["driver": "codex", "enabled": true, "installed": true, "status": "error", "auth": ["status": "unauthenticated"]])
    #expect(SignIn.status(out, name: "Codex", nil) == "Sign in to use it here.")
    let off = Provider(["driver": "codex", "enabled": false, "auth": ["status": "unknown"]])
    #expect(SignIn.status(off, name: "Codex", nil) == "Turn on Codex to sign in.")
  }

  @Test func installButtons() {
    let missing = Provider([
      "driver": "codex", "enabled": true, "installed": false, "status": "error", "auth": ["status": "unknown"],
      "setup": ["canInstall": true],
    ])
    let idle = Installation(["phase": "idle", "totalBytes": 120_000_000])
    #expect(idle.action(missing, name: "Codex") == "Install Codex")
    #expect(idle.note(missing, machine: "Mini") == "Runs OpenAI's installer, which may also change your shell profile.")
    let running = Installation(["phase": "downloading", "downloadedBytes": 30_000_000, "totalBytes": 120_000_000])
    #expect(running.action(missing, name: "Codex") == nil)
    #expect(running.progress("Codex") == "Downloading 30 MB of 120 MB.")
    #expect(running.fraction == 0.25)
    #expect(Installation(["phase": "failed"]).action(missing, name: "Codex") == "Retry Installation")
  }
}

@Suite struct BannerTests {
  private func provider(_ changes: JSON) -> Provider {
    let base: JSON = [
      "instanceId": "codex", "driver": "codex", "enabled": true, "installed": true, "status": "ready",
      "auth": ["status": "authenticated"],
    ]
    return Provider(base.patched(set: changes, reset: nil))
  }

  @Test func readyProvidersSayNothing() {
    #expect(Banners.notice(provider([:]), machine: "Mini") == nil)
    #expect(Banners.notice(provider(["status": "disabled"]), machine: "Mini") == nil)
  }

  @Test func signedOutOffersSetUp() {
    let notice = Banners.notice(
      provider(["status": "error", "auth": ["status": "unauthenticated"], "setup": ["canAuthenticate": true]]), machine: "Mini")
    #expect(notice?.title == "Codex is not signed in on Mini")
    #expect(notice?.needsSetup == true)
  }

  @Test func brokenVersionsAreNamed() {
    let notice = Banners.notice(
      provider(["version": "1.0.0", "compatibilityAdvisory": ["status": "broken", "message": "Drops turns."]]), machine: "Mini")
    #expect(notice?.title == "Codex v1.0.0 is known to be broken")
    #expect(notice?.message == "Drops turns.")
  }

  @Test func limitComesFromTheLastTurn() {
    let runs: [JSON] = [
      ["id": "one", "status": "completed", "ordinal": 1],
      ["id": "two", "status": "failed", "ordinal": 2, "completedAt": "2026-12-31T10:00:00.000Z"],
    ]
    let items: [JSON] = [
      ["type": "error", "runId": "two", "failure": ["class": "usage_limit", "resetAt": "2026-12-31T12:00:00.000Z"]]
    ]
    let limit = Banners.limit(
      runs: runs, items: items, recovery: ["runId": "two", "resetAt": "2026-12-31T12:00:00.000Z", "autoResume": true])
    #expect(limit?.canSchedule == true)
    #expect(limit?.autoResume == true)
    #expect(Banners.limit(runs: Array(runs.prefix(1)), items: items, recovery: nil) == nil)
  }
}
