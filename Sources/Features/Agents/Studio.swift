import AppKit
import O2Core
import SwiftUI
import T3Kit

/// Made-up answers and places to look, set only by the steps of dev/studio.sh.
@Observable final class AgentsStudio {
  static let shared = AgentsStudio()

  /// A part of the open page to bring into view.
  var scroll: String?
  var draft: McpDraft?
  var requests: [SecretRequest] = []
  var limit: Banners.Limit?
}

extension AgentsFeature {
  /// Sign-ins, installs and MCP sign-ins are refused in tests, so their answers are given here.
  static func addStudioSteps(to app: inout Extensions) {
    app.studioSteps["agents-open"] = { value, _, _ in Store.shared.selected = value.isEmpty ? nil : value }
    app.studioSteps["agents-scroll"] = { value, _, _ in AgentsStudio.shared.scroll = value }
    app.studioSteps["agents-add"] = { value, _, model in
      AddDraft.current = AddDraft()
      Store.shared.sheet = .addAgent
      let parts = value.split(separator: " ", maxSplits: 1).map(String.init)
      guard let server = Store.shared.machine(model), let kind = parts.first else { return }
      let taken = Instances.takenIDs(Store.shared.settings(of: server))
      AddDraft.current.choose(kind == "registry" ? .registry : kind == "manual" ? .manual : kind == "chatgpt" ? .chatGPT : .driver(kind), taken: taken)
      if parts.count > 1 { AddDraft.current.label = parts[1] }
    }
    // `agents-registry:[…]` shows made-up search results, so no search leaves the machine.
    app.studioSteps["agents-registry"] = { value, _, _ in AddDraft.current.results = json(value)?.array }
    app.studioSteps["agents-signin"] = { value, _, model in each(model) { Store.shared.signIns[$0] = json(value).map(SignIn.init) } }
    app.studioSteps["agents-install"] = { value, _, model in each(model) { Store.shared.installs[$0] = json(value).map(Installation.init) } }
    // `agents-provider:{json}` lays made-up fields over the open provider, or the first that is on.
    app.studioSteps["agents-provider"] = { value, _, model in
      guard let server = Store.shared.machine(model) else { return }
      let id = Store.shared.selected ?? Store.shared.providers(of: server).first { $0.enabled }?.id ?? ""
      Store.shared.overrides[id] = json(value)
    }
    app.studioSteps["agents-sheet"] = { value, _, model in
      guard let server = Store.shared.machine(model) else { return }
      let parts = value.split(separator: " ").map(String.init)
      let provider = Store.shared.selected ?? ""
      let settings = Store.shared.settings(of: server)
      switch parts.first {
      case "variable": Store.shared.sheet = .variable(provider: provider, name: parts.count > 1 ? parts[1] : nil)
      case "model": Store.shared.sheet = .model(provider: provider, slug: parts.count > 1 ? parts[1] : nil)
      case "mcp": Store.shared.sheet = .mcp(.add(project: Store.shared.project))
      case "mcp-edit":
        guard parts.count > 1, let config = settings["mcpServers"]?[parts[1]] else { return print("no such server") }
        Store.shared.sheet = .mcp(.edit(name: parts[1], config: config, project: nil))
      case "secret": Store.shared.sheet = Secrets.saved(settings).first.map(Sheet.secret)
      case "secret-provider": Store.shared.sheet = .secretProvider(id: parts.count > 1 ? parts[1] : nil)
      default: Store.shared.sheet = nil
      }
    }
    app.studioSteps["agents-project"] = { value, _, model in
      Store.shared.project = model.servers.flatMap(\.shell.projects).first { $0.title == value }?.id
    }
    app.studioSteps["agents-gateway"] = { value, _, model in
      guard let server = Store.shared.machine(model) else { return }
      ToolsStore.shared.gateways[ToolsStore.shared.key(server, Store.shared.project)] = json(value)
    }
    app.studioSteps["agents-tools"] = { value, _, model in
      guard let server = Store.shared.machine(model) else { return }
      ToolsStore.shared.lists[ToolsStore.shared.key(server, Store.shared.project)] = json(value)
    }
    app.studioSteps["agents-found"] = { value, _, model in
      guard let server = Store.shared.machine(model) else { return }
      ToolsStore.shared.found[server.id] = json(value)
    }
    app.studioSteps["agents-secret-request"] = { value, _, model in
      // The open thread is the one that asks.
      let thread = JSON.string(model.selectedThread?.id ?? "")
      AgentsStudio.shared.requests = json(value).flatMap { SecretRequest($0.patched(set: ["threadId": thread], reset: nil)) }.map { [$0] } ?? []
    }
    app.studioSteps["agents-limit"] = { value, _, _ in
      guard let failure = json(value) else { return AgentsStudio.shared.limit = nil }
      AgentsStudio.shared.limit = Banners.limit(
        runs: [["id": "made-up", "status": "failed", "ordinal": 1]],
        items: [["type": "error", "runId": "made-up", "failure": failure]], recovery: nil)
    }
    // `agents-change:provider={json}` sends a change to one provider's settings, as the controls do.
    app.studioSteps["agents-change"] = { value, _, model in
      let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
      guard let server = Store.shared.machine(model), parts.count == 2, let fields = json(parts[1])?.object else { return }
      let saved = await Store.shared.change(server, parts[0]) { instance in fields.reduce(instance) { $0.with($1.key, $1.value) } }
      print("saved:", saved)
    }
    // `agents-patch:{json}` sends a settings change, and `agents-mcp:{name,config}` saves a server as the form does.
    app.studioSteps["agents-patch"] = { value, _, model in
      guard let server = Store.shared.machine(model), let patch = json(value) else { return }
      print("saved:", await Store.shared.update(server) { _ in .init(patch: patch) })
    }
    app.studioSteps["agents-draft"] = { value, _, _ in
      guard let fields = json(value) else { return }
      var draft = McpDraft(name: fields["name"]?.string ?? "", transport: fields["transport"])
      // A made-up secret, so the field shows that something is typed without showing what.
      for index in draft.variables.indices where draft.variables[index].sensitive { draft.variables[index].value = "made-up" }
      AgentsStudio.shared.draft = draft
    }
    // What the panes would show, without any value a machine keeps to itself.
    app.studioSteps["agents-print"] = { value, _, model in
      guard let server = Store.shared.machine(model) else { return print("no machine") }
      let settings = Store.shared.settings(of: server)
      switch value {
      case "secrets": for secret in Secrets.saved(settings) { print("secret:", secret.name, "|", secret.owner) }
      case "rows":
        for row in Store.shared.rows(of: server) {
          let provider = Store.shared.provider(row.id, of: server)
          print("row:", row.id, row.name, Instances.isEnabled(row.instance) ? Status.summary(provider).headline : "Off")
        }
      default: print(value, settings[value]?.serialized() ?? "unset")
      }
      print("failure:", Store.shared.failure ?? "none")
    }
    // A sheet is never put on screen in a test, so keys and typing go straight to its window:
    // `agents-sheet-key:return` or `escape` presses its button, `agents-sheet-type` fills a field.
    app.studioSteps["agents-sheet-key"] = { value, main, _ in
      let (code, text): (UInt16, String) = value == "escape" ? (53, "\u{1B}") : (36, "\r")
      guard let sheet = sheetWindow(besides: main), let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: sheet.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
      else { return print("no sheet") }
      if !sheet.performKeyEquivalent(with: event) { print("nobody took", value) }
    }
    // `agents-sheet-type:0 text` types into the sheet's first field, as a person who tabbed there.
    app.studioSteps["agents-sheet-type"] = { value, main, _ in
      let parts = value.split(separator: " ", maxSplits: 1).map(String.init)
      func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap(fields) }
      guard parts.count == 2, let sheet = sheetWindow(besides: main), let content = sheet.contentView else { return print("no sheet") }
      let all = fields(content)
      guard let index = Int(parts[0]), all.indices.contains(index), sheet.makeFirstResponder(all[index]),
        let editor = sheet.firstResponder as? NSTextView else { return print("no field, the sheet has \(all.count)") }
      editor.selectAll(nil)
      editor.insertText(parts[1], replacementRange: editor.selectedRange())
    }
    // `agents-confirm` answers the open dialog yes. A test never opens one, so it can't be clicked.
    app.studioSteps["agents-confirm"] = { _, _, _ in
      guard let confirmation = Store.shared.confirmation else { return print("nothing to confirm") }
      print("confirming:", confirmation.title, "|", confirmation.message)
      Store.shared.confirmation = nil
      await confirmation.run()
    }
  }

  private static func sheetWindow(besides main: NSWindow) -> NSWindow? {
    NSApp.windows.last { $0 !== main && !$0.isVisible && String(describing: type(of: $0)).contains("Sheet") }
  }

  private static func json(_ text: String) -> JSON? { try? JSON.parse(text) }

  /// The open provider's key.
  private static func each(_ model: AppModel, _ body: (String) -> Void) {
    if let server = Store.shared.machine(model), let id = Store.shared.selected { body(Store.shared.key(server, id)) }
  }
}
