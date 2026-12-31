import AppKit
import O2Core

/// Stand-ins for a microphone, a voice and the keys, so a test run can drive this part unseen.
/// Everything here goes to the made-up Mac, which is the only one a test run has.
extension VoiceFeature {
  static func addStudioSteps(to app: inout Extensions) {
    app.studioSteps["voice"] = { value, window, model in
      guard let mac = mac as? MadeUpMac else { return }
      let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
      let what = parts.first ?? ""
      let argument = parts.count > 1 ? parts[1] : ""
      let dictation = Dictation.shared
      let prefs = VoicePrefs.shared

      // Real events through the app's queue, so they meet the same watchers as a person's keys.
      @MainActor func key(_ type: NSEvent.EventType, _ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags, repeats: Bool = false) {
        guard let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: repeats, keyCode: code)
        else { return }
        NSApp.postEvent(event, atStart: false)
      }

      switch what {
      case "press": key(.keyDown, 2, "d", [.command, .shift])
      case "repeat": key(.keyDown, 2, "d", [.command, .shift], repeats: true)
      case "release": key(.keyUp, 2, "d", [.command, .shift])
      case "escape": key(.keyDown, 53, "\u{1b}", [])
      case "toggle": if dictation.phase == .idle { dictation.start(model) } else { dictation.stop() }
      case "discard": dictation.cancel()
      case "level": mac.hear(.level(Double(argument) ?? 0.5))
      case "guess": mac.hear(.guess(argument))
      case "words": mac.hear(.words(argument))
      case "last": mac.listening?.last = argument
      case "lose": mac.hear(.failed(.disconnected))
      case "deny": mac.allows = false
      case "allow": mac.allows = true
      case "no-microphone": mac.microphones = []
      case "no-model": mac.installed = []
      case "downloaded": mac.downloaded = Double(argument) ?? 1
      case "download": dictation.download(argument.isEmpty ? "en-US" : argument)
      case "dismiss": dictation.trouble = nil
      // A made-up clean-up: it answers with the text given, or never when none is.
      case "cleaner":
        dictation.cleaner = { _ in
          if argument.isEmpty { try await Task.sleep(for: .seconds(600)) }
          return argument
        }
      case "skip": dictation.skipCleanup()
      case "set":
        let pair = argument.split(separator: "=", maxSplits: 1).map(String.init)
        let now = pair.count > 1 ? pair[1] : ""
        switch pair.first {
        case "cleanup": prefs.settings.cleansUp = now == "on"
        case "dictation": prefs.settings.dictation = now == "on"
        case "mode": prefs.settings.shortcutMode = .init(rawValue: now) ?? .auto
        case "cue": prefs.settings.correctionCue = now
        case "language": prefs.settings.language = now
        case "word":
          let word = now.split(separator: "|", maxSplits: 1).map(String.init)
          if case .success(let entry) = Words.entry(word.first ?? "", aliases: word.count > 1 ? word[1] : "", in: prefs.settings.dictionary) {
            prefs.settings.dictionary.append(entry)
          }
        default: print("no setting \(argument)")
        }
      // The caret or selection in the message box, as `caret:4` or `caret:4+3`.
      case "caret":
        let numbers = argument.split(separator: "+").compactMap { Int($0) }
        MessageBox.field(model)?.setSelectedRange(NSRange(location: numbers[0], length: numbers.count > 1 ? numbers[1] : 0))
      // Typing while it listens.
      case "type": MessageBox.field(model)?.insertText(argument, replacementRange: NSRange(location: NSNotFound, length: 0))
      case "read": Extensions.app.commands.first { $0.id == "voice.readAloud" }?.run(model)
      case "next": mac.advance(to: Reader.shared.index + 1)
      case "pause": Extensions.app.commands.first { $0.id == "voice.pause" }?.run(model)
      case "stop-reading": Reader.shared.stop()
      case "speed": Reader.shared.setSpeed(Double(argument) ?? 1)
      case "actions": print("message actions:", Extensions.app.messageActions.map(\.id))
      case "state":
        let field = MessageBox.field(model)
        print(
          "[\(argument)] \(dictation.phase) | draft \(model.draft.debugDescription) | caret",
          field.map { "\($0.selectedRange().location)+\($0.selectedRange().length)" } ?? "no box", "| trouble",
          dictation.trouble.map(\.title) ?? "none", "| heard with", mac.options.map { "\($0.language) \($0.microphone) \($0.terms)" } ?? "-",
          "| running", model.openThread?.detail.activeRun != nil)
      case "reading":
        print(
          "[\(argument)] reading", Reader.shared.id == nil ? "nothing" : "\(Reader.shared.index + 1) of \(Reader.shared.sentences.count)",
          Reader.shared.isPaused ? "paused" : "", "| speed \(mac.speechSpeed) |", mac.spoken.prefix(6))
      default: print("unknown voice step \(value)")
      }
    }
  }
}
