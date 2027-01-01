import AppKit
import O2Core
import SwiftUI
import T3Kit

/// Dictation into the message box, and reading answers aloud.
package enum VoiceFeature: FeatureModule {
  /// A test run never gets the real microphone or voices.
  static let mac: any SpeechMac = AppModel.isStudio ? MadeUpMac() : AppleMac()

  package static func add(to app: inout Extensions) {
    app.composerButtons.append { AnyView(MicButton()) }
    app.threadBanner { _ in ReaderBar() }
    app.messageActions.append(
      MessageAction("voice.read", help: "Read Aloud", symbol: "speaker.wave.2") { entry, _ in
        if let text = answer(entry) { read(entry.id, text) }
      })
    app.readAloud = { id, text in
      Reader.shared.stop()
      read(id, text)
    }
    app.spoken = { Reader.shared.id.map { ($0, Reader.shared.sentence) } }
    app.isAddingWords = { Dictation.shared.isDictating }
    app.beforeSend.append { _ in await Dictation.shared.finish() }
    app.settings.append(SettingsPane("voice", title: "Voice", symbol: "mic", order: 45) { VoicePane() })
    app.settingsEntries += entries
    app.commands += commands
    addStudioSteps(to: &app)
  }

  private static func read(_ id: String, _ markdown: String) {
    // The microphone would write down what is read to it.
    Dictation.shared.stop()
    Reader.shared.toggle(id, markdown)
    if Reader.shared.hadNothing { NSSound.beep() }
  }

  private static func answer(_ entry: Entry) -> String? {
    if case .assistant(let text) = entry.content { text } else { nil }
  }

  private static func lastAnswer(_ model: AppModel) -> Entry? {
    model.openThread?.detail.entries.last { answer($0) != nil }
  }

  private static var commands: [AppCommand] {
    let dictation = Dictation.shared
    let reader = Reader.shared
    return [
      AppCommand(
        "composer.dictation", title: { _ in dictation.isDictating ? "Stop Dictating" : "Dictate Message" }, symbol: "mic", menu: .edit,
        group: 20, shortcut: .init("d", [.command, .shift]),
        isAvailable: { dictation.isDictating || (dictation.prefs.settings.dictation && Dictation.hasMessageBox($0)) }
      ) { model in dictation.shortcut(model, event: NSApp?.currentEvent) },
      AppCommand(
        "voice.discard", "Discard Dictation", symbol: "xmark", menu: .edit, group: 20,
        isAvailable: { _ in dictation.isDictating }) { _ in dictation.cancel() },
      AppCommand(
        "voice.readAloud", "Read Last Answer Aloud", symbol: "speaker.wave.2", menu: .thread, group: 40,
        isAvailable: { lastAnswer($0) != nil }
      ) { model in
        if let entry = lastAnswer(model), let text = answer(entry) { read(entry.id, text) }
      },
      AppCommand(
        "voice.pause", title: { _ in reader.isPaused ? "Resume Reading" : "Pause Reading" }, symbol: "playpause", menu: .thread, group: 40,
        isAvailable: { _ in reader.id != nil }
      ) { _ in
        if reader.isPaused { reader.resume() } else { reader.pause() }
      },
      AppCommand("voice.stop", "Stop Reading", symbol: "stop", menu: .thread, group: 40, isAvailable: { _ in reader.id != nil }) { _ in
        reader.stop()
      },
    ]
  }

  private static var entries: [SettingsEntry] {
    let dictation = [
      ("voice.dictation", "Dictation", "microphone speech to text off"), ("voice.language", "Dictation language", "speech"),
      ("voice.model", "Speech model", "download apple transcription"), ("voice.microphone", "Microphone", "input device"),
      ("voice.shortcut", "Dictation shortcut", "hold toggle push to talk"), ("voice.silence", "Skip silence", "silence filtering noise"),
      ("voice.fillers", "Remove filler words", "um uh hesitation"), ("voice.dictionary", "Your dictionary", "words terms spelling alias"),
      ("voice.cleanup", "Clean up transcripts", "punctuation correction cue instructions"),
    ]
    let reading = [
      ("voice.voice", "Read-aloud voice", "speech synthesis"), ("voice.speed", "Read-aloud speed", "rate"),
      ("voice.skipCode", "Skip code blocks", "read aloud"),
    ]
    return dictation.map { SettingsEntry(id: $0.0, title: $0.1, pane: "voice", section: "Dictation", terms: $0.2) }
      + reading.map { SettingsEntry(id: $0.0, title: $0.1, pane: "voice", section: "Read Aloud", terms: $0.2) }
  }
}
