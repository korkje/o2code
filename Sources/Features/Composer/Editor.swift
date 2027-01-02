import AppKit
import O2Core
import SwiftUI
import T3Kit

extension PromptTextView {
  func attach(_ board: NSPasteboard, inline: Bool = false) -> Bool {
    guard let model, let draft, !draft.sending else { return false }
    if !inline, let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
      for url in urls { draft.attach(url, model: model) }
      return true
    }
    if var value = board.string(forType: .string) {
      value = draft.adopted(value, model)
      // Pasting as is, with ⌘⇧V, leaves keys in the text.
      if !inline, let paste = Secrets.detectAll(value) {
        // A single key goes to the agent that asks for one.
        if paste.secrets.count == 1, paste.text.isEmpty, let thread = model.selectedThread?.ref,
          Extensions.app.takeSecret?(paste.secrets[0].value, thread) == true { return true }
        if draft.canStoreSecrets(model) {
          draft.catchKeys(paste.secrets)
          value = paste.text
          if value.isEmpty && selectedRange().length == 0 { return true }
        }
      }
      if !inline && Message.asFile(value, remaining: 120000 - (string.utf16.count - selectedRange().length)) {
        draft.attach(FileInfo.temporary("Pasted text.txt"), data: Data(value.utf8), model: model)
      } else { insertText(value, replacementRange: selectedRange()) }
      return true
    }
    if !inline {
      if let bytes = board.data(forType: .png) {
        draft.attach(FileInfo.temporary("Pasted image.png"), data: bytes, model: model)
        return true
      }
      if let bytes = board.data(forType: .tiff) {
        Task {
          if let png = await Self.png(bytes) { draft.attach(FileInfo.temporary("Pasted image.png"), data: png, model: model) }
          else { model.problem = "The pasted image couldn’t be read." }
        }
        return true
      }
    }
    return false
  }

  @concurrent nonisolated private static func png(_ data: Data) async -> Data? {
    NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
  }

  func dismissMenu() {
    search?.cancel()
    suggestions.trigger = nil
    popover.close()
  }

  /// What is typed at the caret, unless it is code or an input method is still composing it.
  func currentTrigger() -> Trigger? {
    guard !hasMarkedText(), selectedRange().length == 0, let text = textStorage?.mutableString,
      let trigger = Trigger.detect(text, at: selectedRange().location),
      !Trigger.inCode(text, at: selectedRange().location),
      // What a reference is called can look like the start of one.
      !links.all.contains(where: { NSIntersectionRange($0.range, trigger.range).length > 0 }) else { return nil }
    return trigger
  }

  func updateMenu() {
    guard let model, let draft, window != nil, isEditable, let trigger = currentTrigger() else { dismissMenu(); return }
    // Esc closes the menu for the word it was opened on.
    if trigger.range.location == dismissed { return }
    dismissed = nil
    guard suggestions.trigger != trigger else { return }
    search?.cancel()
    // The last answers stay until the next ones come, so the menu doesn't blink while typing.
    if suggestions.trigger?.kind != trigger.kind { suggestions.items = [] }
    suggestions.trigger = trigger
    suggestions.selected = 0
    suggestions.status = switch trigger.kind {
    case .skill: "Searching workspace skills…"
    case .path: "Searching workspace files…"
    case .pullRequest: "Searching pull requests…"
    case .slash: ""
    }
    suggestions.choose = { [weak self] index in self?.choose(index) }
    let colon = (string as NSString).substring(with: trigger.range).hasPrefix(":")
    search = Task { [weak self] in
      do {
        let items = try await Completion.items(trigger, colon: colon, model: model, draft: draft) { local in
          guard let self, self.suggestions.trigger == trigger, !local.isEmpty else { return }
          self.suggestions.items = local
          self.showMenu()
        }
        try Task.checkCancellation()
        guard let self, self.suggestions.trigger == trigger else { return }
        self.suggestions.items = items
        self.suggestions.selected = min(self.suggestions.selected, max(0, items.count - 1))
        self.suggestions.status = Completion.nothing(trigger, model)
        // A colon is mostly punctuation, so that menu only opens when something matches.
        if colon && items.isEmpty { self.popover.close() } else { self.showMenu() }
      } catch {
        guard !Task.isCancelled, let self, self.suggestions.trigger == trigger else { return }
        self.suggestions.items = []
        self.suggestions.status = trigger.kind == .pullRequest
          ? "Pull requests could not be read for this project." : "Couldn’t search. Type again to retry."
        self.showMenu()
      }
    }
    // Commands and skills need nothing from the server, so their menu opens with the key.
    if trigger.kind == .path || trigger.kind == .pullRequest { showMenu() }
  }

  private func showMenu() {
    guard let window, !hasMarkedText(), suggestions.trigger != nil else { return }
    if popover.contentViewController == nil {
      popover.behavior = .semitransient
      popover.animates = false
      popover.contentViewController = NSHostingController(rootView: CompletionList(menu: suggestions))
    }
    popover.contentSize = NSSize(width: CompletionList.width, height: CompletionList.height(suggestions.items.count))
    if !popover.isShown {
      let caret = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
      popover.show(relativeTo: convert(window.convertFromScreen(caret), from: nil), of: self, preferredEdge: .minY)
      window.makeFirstResponder(self)
    }
  }

  /// Puts text where the trigger was, and takes the space that followed it.
  private func replace(_ range: NSRange, with text: String) {
    var range = range
    let value = string as NSString
    if text.hasSuffix(" "), NSMaxRange(range) < value.length, value.character(at: NSMaxRange(range)) == 32 { range.length += 1 }
    insertText(text, replacementRange: range)
  }

  func choose(_ index: Int) {
    guard let trigger = suggestions.trigger, let item = suggestions.items[safe: index], let draft, let model,
      currentTrigger() == trigger else { return }
    dismissMenu()
    switch item.action {
    case .insert(let text): replace(trigger.range, with: text + " ")
    case .context(let context):
      replace(trigger.range, with: "")
      draft.cursor = trigger.range.location
      model.attach(context)
      draft.anchor(model)
    case .unavailable: NSSound.beep()
    case .model:
      replace(trigger.range, with: "")
      draft.popup = "modelPicker.toggle"
    case .secret:
      replace(trigger.range, with: "")
      draft.startAddingSecret(model, at: trigger.range.location)
    case .fork:
      replace(trigger.range, with: "")
      Task { await draft.fork(model, question: nil) }
    case .clear:
      replace(trigger.range, with: "")
      draft.fresh = true
      draft.save(model)
    case .skillText(let path):
      let original = string
      Task { [weak self] in
        guard let folder = model.folder, let connection = model.server?.connection else { return }
        do {
          let file = try await connection.call("projects.readFile", ["cwd": JSON(folder), "relativePath": JSON(path)])
          guard let self, self.string == original, self.currentTrigger() == trigger,
            model.composerKey == draft.key, model.folder == folder else { return }
          let instructions = Self.instructions(file["contents"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          guard file["exists"] != false, file["truncated"] != true, !instructions.isEmpty else {
            model.problem = "The complete skill couldn’t be read. Your prompt is unchanged."
            return
          }
          self.replace(trigger.range, with: instructions)
        } catch { model.problem = "The skill’s file couldn’t be read." }
      }
    }
    window?.makeFirstResponder(self)
  }

  /// A skill's file without the settings at its top.
  static func instructions(_ file: String) -> String {
    String(file.replacing(/^---\r?\n[\s\S]*?\r?\n---[ \t]*(\r?\n|$)/, with: "").drop(while: \.isNewline))
  }

  /// Whether an arrow would leave the text: on the first line for up, on the last for down.
  private func onEdge(top: Bool) -> Bool {
    guard selectedRange().length == 0, let layout = layoutManager else { return false }
    let value = string as NSString
    let caret = selectedRange().location
    if value.length == 0 { return true }
    // A newline between the caret and the edge settles it without laying anything out.
    let rest = NSRange(location: top ? 0 : caret, length: top ? caret : value.length - caret)
    if value.rangeOfCharacter(from: .newlines, range: rest).location != NSNotFound { return false }
    if rest.length > 2000 { return false }
    func line(_ character: Int) -> CGFloat {
      if character >= value.length && layout.extraLineFragmentTextContainer != nil { return layout.extraLineFragmentRect.minY }
      let glyph = layout.glyphIndexForCharacter(at: min(character, value.length - 1))
      return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
    }
    return line(caret) == line(top ? 0 : value.length)
  }

  private func listEdit(_ make: (NSString, Int) -> Lists.Edit?) -> Lists.Edit? {
    let text = string as NSString
    let caret = selectedRange()
    guard caret.length == 0, !Trigger.inCode(text, at: caret.location) else { return nil }
    return make(text, caret.location)
  }

  /// A new line, which in a list is its next item.
  func addLine() {
    if let edit = listEdit({ Lists.newline($0, at: $1) }) { insertText(edit.text, replacementRange: edit.range) } else { insertNewlineIgnoringFieldEditor(nil) }
  }

  func handle(_ event: NSEvent) -> Bool {
    guard !hasMarkedText(), let draft, let model else { return false }
    let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
    let code = event.keyCode
    if code == 9 && flags == [.command, .shift] { return attach(.general, inline: true) }
    if popover.isShown && flags.isEmpty {
      if code == 53 {
        dismissed = suggestions.trigger?.range.location
        dismissMenu()
        return true
      }
      if !suggestions.items.isEmpty {
        if code == 125 || code == 126 {
          let n = suggestions.items.count
          suggestions.selected = (suggestions.selected + (code == 125 ? 1 : n - 1)) % n
          return true
        }
        if [36, 48, 76].contains(code) { choose(suggestions.selected); return true }
      }
    }
    if code == 126, flags == .option, selectedRange() == NSRange(location: 0, length: 0), draft.editing == nil,
      let item = model.openThread?.detail.queued.last {
      Task { await draft.edit(item.id, model) }
      return true
    }
    if flags.isEmpty {
      if string.isEmpty, draft.files.isEmpty, model.contexts.isEmpty, let suggestion = draft.suggestion {
        if code == 48 || code == 124 { insertText(suggestion, replacementRange: selectedRange()); draft.suggestion = nil; return true }
        if code == 53 { draft.suggestion = nil; return true }
      }
      if code == 53 && draft.editing != nil { draft.cancelEdit(model); return true }
      if (code == 126 || code == 125) && onEdge(top: code == 126) { return draft.history(older: code == 126, model) }
    }
    if code == 48, flags.isEmpty || flags == .shift, let edit = listEdit({ Lists.shift($0, at: $1, out: flags == .shift) }) {
      let caret = selectedRange().location
      insertText(edit.text, replacementRange: edit.range)
      setSelectedRange(NSRange(location: max(edit.range.location, caret + edit.text.utf16.count - edit.range.length), length: 0))
      return true
    }
    if code == 36 || code == 76 {
      let needsCommand = Choices.shared.sendNeedsCommand(string)
      if flags == [.command, .shift] || flags == .control {
        if let thread = model.openThread, let first = thread.detail.queued.first, let active = thread.detail.activeRun {
          model.run(.sendQueuedNow(threadId: thread.id.id, runId: first.id, activeRunId: active.id))
        } else if needsCommand, flags != .control {
          Task { await draft.send(model, alternate: true) }
        }
        return true
      }
      if flags == .command || flags == [.command, .option] {
        let after = flags.contains(.option) && !model.composingNew
        Task { await draft.send(model, alternate: !after && !needsCommand, newAfter: after) }
        return true
      }
      if flags == .shift || flags == .option { addLine(); return true }
    }
    return false
  }
}
