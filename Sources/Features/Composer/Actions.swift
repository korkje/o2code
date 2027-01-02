import AppKit
import O2Core
import T3Kit

extension ComposerFeature {
  static func register(_ app: inout Extensions) {
    func add(_ id: String, _ title: String, _ key: String, _ modifiers: NSEvent.ModifierFlags = [.command, .shift],
      when available: @escaping (AppModel) -> Bool = { _ in true }, action: ((AppModel, Draft) -> Void)? = nil) {
      app.commands.append(AppCommand(id, title, shortcut: .init(key, modifiers), isAvailable: { model in
        (model.composingNew || model.openThread != nil) && available(model)
      }) { model in
        let draft = Draft.current(model)
        if let action { action(model, draft) } else { draft.popup = draft.popup == id ? nil : id }
      })
    }
    let new: (AppModel) -> Bool = { $0.composingNew }
    add("composer.stash", "Stash or Restore Prompt", "s", .command, when: { _ in true }) { model, draft in draft.stash(model) }
    add("modelPicker.toggle", "Choose Model", "m")
    add("composer.host", "Choose Machine", "h", when: new)
    add("composer.effort", "Model Options", "e")
    add("composer.mode", "Choose Permissions", "a")
    add("composer.workspace", "Choose Workspace", "x", when: new)
    add("composer.branch", "Choose Branch", "g", when: new)
    add("composer.previousWorktree", "Choose Earlier Worktree", "l", when: new)
    for delta in [-1, 1] {
      let up = delta == 1
      add(up ? "composer.increaseEffort" : "composer.decreaseEffort", up ? "Increase Effort" : "Decrease Effort",
        up ? "." : ",", [.control, .shift], when: { _ in true }) { model, _ in
        guard let option = model.effort else { return }
        let draft = Draft.current(model)
        let index = option.choices.firstIndex { $0.id == draft.level(option, model) } ?? 0
        if let next = option.choices[safe: index + delta] { draft.set(option, to: next.id, model) }
      }
      add(up ? "modelPicker.nextProvider" : "modelPicker.previousProvider", up ? "Next Agent" : "Previous Agent",
        up ? "\u{f701}" : "\u{f700}", when: { ["modelPicker.toggle", "composer.effort"].contains(Draft.current($0).popup) }) { model, draft in
        draft.switchAgent(delta, model: model)
      }
    }
    let focused: (AppModel) -> Bool = { model in
      guard let field = NSApp.keyWindow?.firstResponder as? PromptTextView else { return false }
      return field.model === model && !field.hasMarkedText()
    }
    add("composer.sendAlternate", "Send Alternate", "\r", .command, when: { focused($0) && $0.openThread?.detail.activeRun != nil }) { model, draft in
      Task { await draft.send(model, alternate: true) }
    }
    add("composer.sendBackground", "Start in Background", "\r", .command, when: { new($0) && focused($0) }) { model, draft in
      Task { await draft.send(model, alternate: true) }
    }
    add("composer.sendAndNewThread", "Send and Open New Thread", "\r", [.command, .option], when: { !new($0) && focused($0) }) { model, draft in
      Task { await draft.send(model, newAfter: true) }
    }
    add("composer.sendAndNextThread", "Send and Go to Next Thread", "\r", .command,
      when: { focused($0) && !new($0) && $0.openThread?.detail.activeRun == nil }) { model, draft in
      Task { await draft.send(model, alternate: true) }
    }
    add("thread.editQueuedMessage", "Edit Last Queued Message", "\u{f700}", .option, when: { focused($0) &&
      (NSApp.keyWindow?.firstResponder as? PromptTextView)?.selectedRange() == NSRange(location: 0, length: 0) }) { model, draft in
      if let item = model.openThread?.detail.queued.last { Task { await draft.edit(item.id, model) } }
    }
    add("thread.steerQueuedMessage", "Send Oldest Queued Message Now", "\r", when: { $0.openThread?.detail.queued.isEmpty == false }) { model, _ in
      if let thread = model.openThread, let first = thread.detail.queued.first, let active = thread.detail.activeRun {
        model.run(.sendQueuedNow(threadId: thread.id.id, runId: first.id, activeRunId: active.id))
      }
    }
    app.commands.append(AppCommand("chat.newWithoutProject", "New Thread Without Project", shortcut: .init("n", [.command, .option])) { model in
      // As in T3, this Mac goes first. The box offers the other machines.
      guard let server = [model.localServer, model.server].compactMap(\.self).first(where: { $0.status == .online }) ?? model.server ?? model.servers.first else { return }
      if !model.composingNew { model.newThread() }
      Draft.current(model).chooseMachine(server, scratch: true, model: model)
    })
  }

  static func studio(_ app: inout Extensions) {
    app.studioSteps["attach"] = { value, _, model in Draft.current(model).attach(URL(filePath: value), model: model) }
    app.studioSteps["composer-retry"] = { _, _, model in
      let draft = Draft.current(model)
      if let file = draft.files.first(where: { $0.failure != nil }) { draft.retry(file, model) }
    }
    app.studioSteps["composer-state"] = { _, window, model in
      let draft = Draft.current(model)
      let view = window.contentView?.first(PromptTextView.self)
      print("Composer", draft.files.map { $0.failure ?? ($0.attachment == nil ? "uploading" : "ready") },
        "text", model.draft.prefix(300).debugDescription, "chips", model.contexts.map(\.label),
        "menu", view?.suggestions.items.prefix(6).map(\.title) ?? [], view?.suggestions.trigger == nil ? "" : view?.suggestions.status ?? "",
        "can send", draft.canSend(model), "editing", draft.editing != nil, "queued", model.openThread?.detail.queued.map(\.text) ?? [],
        "stash", draft.stashes.count, "popup", draft.popup ?? "-", "problem", model.problem ?? "")
      if draft.canStoreSecrets(model) {
        print("Composer keys", draft.keys.map { draft.isDuplicate($0, model) ? $0.name + " (duplicate)" : $0.name },
          "sheet", draft.adding != nil, "blocked", draft.secretBlock(model) ?? "-",
          "saved", Secrets.saved(in: model.draft).map(\.name))
      }
    }
    // The buttons on a waiting key: secure, paste=1, plain=1, replace=2, rename=1=NAME, remove=1.
    app.studioSteps["composer-secret"] = { value, _, model in
      let draft = Draft.current(model)
      let parts = value.split(separator: "=").map(String.init)
      let id = parts[safe: 1].flatMap { Int($0) } ?? 0
      switch parts.first {
      case "secure": await draft.secureKeys(model)
      case "plain": draft.pasteAsIs(id, model)
      case "replace": draft.replaceExisting(id, model)
      case "rename": draft.rename(id, to: parts[safe: 2] ?? "", model)
      case "remove": draft.removeKey(id)
      default: print("no secret step")
      }
    }
    // Fills in the `/secret` sheet and presses its buttons: NAME=value, then add or cancel.
    app.studioSteps["composer-sheet"] = { value, window, _ in
      @MainActor func fields(_ view: NSView) -> [NSTextField] {
        (view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? view.subviews.flatMap(fields)
      }
      guard let sheet = NSApp.windows.first(where: { $0 !== window && $0.contentView.map(fields)?.count ?? 0 >= 2 }),
        let content = sheet.contentView else { return print("no sheet") }
      if value == "add" || value == "cancel" {
        let code: UInt16 = value == "add" ? 36 : 53
        let characters = value == "add" ? "\r" : "\u{1b}"
        guard let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber, context: nil,
          characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
        print("sheet \(value):", sheet.performKeyEquivalent(with: event))
        return
      }
      let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
      // The value first, so that a given name replaces the one read from the value.
      for (field, text) in zip(fields(content), [parts[safe: 1] ?? "", parts.first ?? ""]) where !text.isEmpty {
        sheet.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: 0, length: field.stringValue.utf16.count))
        try? await Task.sleep(for: .milliseconds(200))
      }
    }
    app.studioSteps["composer-choose"] = { value, window, _ in
      window.contentView?.first(PromptTextView.self)?.choose(Int(value) ?? 0)
    }
    app.studioSteps["composer-clear"] = { _, _, model in Draft.current(model).clear(model) }
    app.studioSteps["composer-popup"] = { value, _, model in Draft.current(model).popup = value.isEmpty ? nil : value }
    /// Agents from a file, for what the test servers don't have, and favorites as agent/model.
    app.studioSteps["composer-agents"] = { path, _, model in
      guard let text = try? String(contentsOfFile: path, encoding: .utf8), let providers = try? JSON.parse(text) else { return print("no agents") }
      model.server?.pretend(providers)
      Draft.current(model).config = ["providers": providers]
    }
    app.studioSteps["composer-favorites"] = { ids, _, _ in Draft.favorites = Set(ids.split(separator: ",").map(String.init)) }
    app.studioSteps["composer-agent"] = { id, _, model in Draft.current(model).providerId = id }
    app.studioSteps["composer-model"] = { id, _, model in
      let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
      model.choice = ModelChoice(agentId: parts[0], model: parts[1])
    }
    app.studioSteps["composer-undo"] = { value, window, _ in
      let manager = window.contentView?.first(PromptTextView.self)?.undoManager
      if value == "redo" { manager?.redo() } else { manager?.undo() }
    }
    app.studioSteps["composer-marked"] = { value, window, _ in
      window.contentView?.first(PromptTextView.self)?.setMarkedText(
        value, selectedRange: NSRange(location: value.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    app.studioSteps["composer-edit"] = { value, _, model in
      guard let queued = model.openThread?.detail.queued, let item = queued[safe: Int(value) ?? 0] else { return }
      let draft = Draft.current(model)
      Task { await draft.edit(item.id, model) }
    }
    app.studioSteps["composer-move"] = { _, _, model in
      guard let queued = model.openThread?.detail.queued, queued.count > 1 else { return }
      Draft.current(model).move(queued[queued.count - 1].id, before: queued[0].id, model)
    }
    /// A quote of an answer, as the transcript attaches one.
    app.studioSteps["composer-quote"] = { words, _, model in
      guard let server = model.server?.environmentId,
        let quote = Quote(NSRange(location: 0, length: words.utf16.count), of: words, environmentId: server,
          threadId: model.selectedThread?.id ?? "studio", messageId: "studio") else { return }
      model.attach(DraftContext(kind: "quote", label: quote.label, fields: ["link": JSON(quote.markdown)]))
    }
    /// Backspace, as often as given, or `show` for a click on the first name in the text.
    app.studioSteps["composer-chip"] = { value, window, _ in
      guard let view = window.contentView?.first(PromptTextView.self) else { return }
      if let times = Int(value) { for _ in 0..<times { view.deleteBackward(nil) } } else { print("shown:", view.showFirst()) }
    }
    app.studioSteps["composer-worktree"] = { _, _, model in model.inNewWorktree = true }
    app.studioSteps["composer-also"] = { id, _, model in
      guard let agent = model.choice?.agentId else { return }
      Draft.current(model).additional.append(ModelChoice(agentId: agent, model: id))
    }
    /// Keystrokes into a long draft, each drawn before the next, to see that typing does not lag.
    app.studioSteps["composer-timing"] = { size, window, _ in
      guard let view = window.contentView?.first(PromptTextView.self) else { return }
      let parts = size.split(separator: "x").compactMap { Int($0) }
      let (length, count) = (parts.first ?? 100_000, parts.count > 1 ? parts[1] : 40)
      view.insertText(String(String(repeating: "A line of an ordinary draft, with some words in it.\n", count: length / 52 + 1).prefix(length)),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      window.displayIfNeeded()
      let clock = ContinuousClock()
      let times = (0..<count).map { _ in
        clock.measure {
          view.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
          window.displayIfNeeded()
          RunLoop.current.run(until: .now)
        }
      }.sorted()
      print("Composer typing at", view.string.utf16.count, "characters: median", times[count / 2], "worst", times[count - 1])
    }
    /// What VoiceOver would name the controls in the window.
    app.studioSteps["composer-labels"] = { _, window, _ in
      var labels: [String] = []
      func walk(_ element: AnyObject, _ depth: Int) {
        guard depth < 60 else { return }
        let role = (element.accessibilityRole?() ?? nil)?.rawValue ?? ""
        if ["AXButton", "AXTextArea", "AXTextField", "AXPopUpButton", "AXCheckBox", "AXMenuButton"].contains(role) {
          let title = (element.accessibilityLabel?() ?? nil) ?? (element.accessibilityTitle?() ?? nil) ?? ""
          labels.append("\(role.dropFirst(2)) \(title.isEmpty ? "(no label)" : title)")
        }
        for child in (element.accessibilityChildren?() ?? nil) ?? [] { walk(child as AnyObject, depth + 1) }
      }
      if let content = window.contentView { walk(content, 0) }
      print("Composer labels", labels.joined(separator: " | "))
    }
    app.studioSteps["composer-paste"] = { size, window, _ in
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      // A number pastes that much text; a path pastes the file, or with "data:" its bytes as an image.
      if let count = Int(size) { board.setString(String(repeating: "a", count: count), forType: .string) }
      else if size.hasPrefix("text:") {
        board.setString(String(size.dropFirst(5)).replacingOccurrences(of: "\\n", with: "\n"), forType: .string)
      }
      else if size.hasPrefix("data:"), let data = try? Data(contentsOf: URL(filePath: String(size.dropFirst(5)))) {
        board.setData(data, forType: .png)
      } else { board.writeObjects([URL(filePath: size).absoluteURL as NSURL]) }
      _ = window.contentView?.first(PromptTextView.self)?.attach(board)
    }
    app.studioSteps["composer-key"] = { key, window, _ in
      guard let view = window.contentView?.first(PromptTextView.self),
        let code = ["up": 126, "down": 125, "tab": 48, "esc": 53, "alternate": 36, "return": 36][key],
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: key == "alternate" ? .command : [],
          timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
          isARepeat: false, keyCode: UInt16(code)) else { return }
      if !view.handle(event), key == "return" { view.doCommand(by: #selector(NSResponder.insertNewline)) }
    }
  }
}
