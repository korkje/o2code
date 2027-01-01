import Foundation
import O2Core
import Testing

@testable import Voice

/// Waits until what runs in the background has caught up.
@MainActor private func until(_ condition: () -> Bool) async {
  for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
  #expect(condition())
}

/// Dictation against the made-up Mac: no microphone, no sound, nothing saved.
@MainActor private struct Rig {
  let mac = MadeUpMac()
  let prefs = VoicePrefs(isKept: false)
  let model = AppModel(store: .init(url: URL(filePath: "/tmp/o2code-tests-no-session.json")))
  let reader: Reader
  let dictation: Dictation

  init() {
    reader = Reader(mac: mac, prefs: prefs)
    dictation = Dictation(mac: mac, prefs: prefs, reader: reader)
    model.destination = .newThread(nil)
  }

  func start() async {
    dictation.start(model)
    await until { dictation.phase == .listening }
  }

  func finish() async {
    dictation.stop()
    await until { dictation.phase == .idle }
  }
}

@Suite @MainActor struct DictationTests {
  @Test func liveWordsLandInTheDraft() async {
    let rig = Rig()
    rig.model.draft = "Please"
    rig.prefs.settings.dictionary = [DictionaryWord(term: "O2 Code", aliases: ["oh two code"])]
    await rig.start()
    #expect(rig.mac.options == ListenOptions(language: "en-US", microphone: "", skipsSilence: true, terms: ["O2 Code"]))
    rig.mac.hear(.guess("open oh two"))
    await until { rig.model.draft == "Please open oh two" }
    rig.mac.listening?.last = "Uh, open oh two code."
    await rig.finish()
    #expect(rig.model.draft == "Please open O2 Code.")
    #expect(rig.dictation.trouble == nil)
  }

  @Test func sendingWaitsForTheLastWords() async {
    let rig = Rig()
    await rig.start()
    rig.mac.hear(.guess("run the"))
    await until { rig.model.draft == "run the" }
    rig.mac.listening?.last = "Run the tests."
    await rig.dictation.finish()
    #expect(rig.dictation.phase == .idle && rig.model.draft == "Run the tests.")

    // A clean-up that takes too long doesn't hold the message back.
    rig.prefs.settings.cleansUp = true
    rig.dictation.cleaner = { _ in
      try await Task.sleep(for: .seconds(60))
      return ""
    }
    rig.model.draft = ""
    await rig.start()
    rig.mac.listening?.last = "Again."
    await rig.dictation.finish(within: .milliseconds(300))
    #expect(rig.dictation.phase == .idle && rig.model.draft == "Again.")
  }

  @Test func discardKeepsWhatThePersonTyped() async {
    let rig = Rig()
    await rig.start()
    rig.mac.hear(.words("spoken"))
    await until { rig.model.draft == "spoken" }
    rig.model.draft = "spoken typed"
    rig.dictation.cancel()
    #expect(rig.model.draft == " typed")
    #expect(rig.dictation.phase == .idle)
    #expect(rig.mac.listening?.isCancelled == true)
  }

  @Test func saysWhatStandsInTheWay() async {
    let refused = Rig()
    refused.mac.allows = false
    refused.dictation.start(refused.model)
    await until { refused.dictation.phase == .idle }
    #expect(refused.dictation.trouble == .refused)

    let bare = Rig()
    bare.mac.installed = []
    bare.dictation.start(bare.model)
    await until { bare.dictation.phase == .idle }
    #expect(bare.dictation.trouble == .needsModel("en-US"))
    bare.mac.downloaded = 1
    bare.dictation.download("en-US")
    await until { bare.dictation.trouble == .ready("en-US") }

    let deaf = Rig()
    deaf.mac.microphones = []
    deaf.dictation.start(deaf.model)
    await until { deaf.dictation.phase == .idle }
    #expect(deaf.dictation.trouble == .noMicrophone)
  }

  @Test func nothingHeardIsSaid() async {
    let rig = Rig()
    await rig.start()
    await rig.finish()
    #expect(rig.dictation.trouble == .noSpeech)
  }

  @Test func leavingWithoutAWordSaysNothing() async {
    let rig = Rig()
    await rig.start()
    rig.model.destination = .settings
    await until { rig.dictation.phase == .idle }
    #expect(rig.dictation.trouble == nil)
  }

  @Test func aLostMicrophoneKeepsWhatWasHeard() async {
    let rig = Rig()
    await rig.start()
    rig.mac.hear(.words("half a thought"))
    rig.mac.hear(.failed(.disconnected))
    await until { rig.dictation.phase == .idle }
    #expect(rig.model.draft == "half a thought")
    #expect(rig.dictation.trouble == .disconnected)
  }

  @Test func endsByItselfAfterTheLongestAndWhenThePersonLooksElsewhere() async {
    let long = Rig()
    long.dictation.longest = 0.1
    await long.start()
    long.mac.listening?.last = "the end"
    await until { long.dictation.phase == .idle }
    #expect(long.model.draft == "the end")

    let away = Rig()
    await away.start()
    away.mac.hear(.words("for the new thread"))
    await until { away.model.draft == "for the new thread" }
    let place = away.model.destination
    away.model.destination = .settings
    await until { away.dictation.phase == .idle }
    away.model.destination = place
    #expect(away.model.draft == "for the new thread")
  }

  @Test func aSentMessageEndsItAndStaysEmpty() async {
    let rig = Rig()
    await rig.start()
    rig.mac.hear(.words("send this"))
    await until { rig.model.draft == "send this" }
    rig.model.draft = ""
    await until { rig.dictation.phase == .idle }
    #expect(rig.model.draft == "")
    #expect(rig.mac.listening?.isCancelled == true)
  }

  @Test func holdingTheShortcutLongEnoughStopsOnRelease() {
    #expect(!Dictation.wasHeld(10.29, since: 10))
    #expect(Dictation.wasHeld(10.3, since: 10))
  }

  @Test func theCleanedTextTakesTheTranscriptsPlace() async {
    let rig = Rig()
    rig.prefs.settings.cleansUp = true
    rig.model.draft = "Note:"
    var asked: Cleanup.Request?
    rig.dictation.cleaner = { request in
      asked = request
      return "200 files."
    }
    await rig.start()
    rig.mac.listening?.last = "two hundred files"
    await rig.finish()
    #expect(rig.model.draft == "Note: 200 files.")
    #expect(asked?.transcript == "two hundred files")
    #expect(asked?.draft == .init(text: "Note:", selection: .init(start: 5, end: 5)))
  }

  @Test func skippedOrFailedCleanUpKeepsTheTranscript() async {
    let skipped = Rig()
    skipped.prefs.settings.cleansUp = true
    skipped.dictation.cleaner = { _ in
      try await Task.sleep(for: .seconds(60))
      return "late"
    }
    await skipped.start()
    skipped.mac.listening?.last = "as said"
    skipped.dictation.stop()
    await until { skipped.dictation.phase == .cleaning }
    skipped.dictation.skipCleanup()
    await until { skipped.dictation.phase == .idle }
    #expect(skipped.model.draft == "as said")
    #expect(skipped.dictation.trouble == nil)

    let failed = Rig()
    failed.prefs.settings.cleansUp = true
    failed.dictation.cleaner = { _ in throw Cleanup.Failure(errorDescription: "No.") }
    await failed.start()
    failed.mac.listening?.last = "as said"
    await failed.finish()
    #expect(failed.model.draft == "as said")
    #expect(failed.dictation.trouble == .notCleaned("No."))
  }

  @Test func startingPausesReading() async {
    let rig = Rig()
    rig.reader.read("a", "One. Two.")
    await rig.start()
    #expect(rig.reader.isPaused && rig.mac.isSpeechPaused)
    rig.dictation.cancel()
  }
}

@Suite @MainActor struct ReaderTests {
  @Test func readsSentenceBySentenceAndStopsAtTheEnd() {
    let mac = MadeUpMac()
    let reader = Reader(mac: mac, prefs: VoicePrefs(isKept: false))
    reader.toggle("a", "One. Two.\n\n```\ncode\n```")
    #expect(mac.spoken == ["One.", "Two."])
    mac.advance(to: 1)
    #expect(reader.sentence == "Two.")
    reader.setSpeed(1.5)
    #expect(mac.spoken == ["Two."])
    #expect(mac.speechSpeed == 1.5 && reader.index == 1)
    reader.pause()
    reader.toggle("a", "")
    #expect(!reader.isPaused)
    mac.advance(to: 1)
    #expect(reader.id == nil)
  }

  @Test func theButtonStopsWhatItStartedAndCodeAloneSaysNothing() {
    let reader = Reader(mac: MadeUpMac(), prefs: VoicePrefs(isKept: false))
    reader.toggle("a", "Text.")
    reader.toggle("a", "Text.")
    #expect(reader.id == nil)
    reader.toggle("b", "```\nonly code\n```")
    #expect(reader.id == nil && reader.hadNothing)
  }
}

@Suite struct RuleTests {
  @Test func picksThePersonsLanguageInTheirRegion() {
    let supported = ["de-DE", "en-GB", "en-US", "fr-CA", "fr-FR"]
    #expect(Languages.pick("", preferred: ["en-GB"], from: supported) == "en-GB")
    #expect(Languages.pick("", preferred: ["nb-NO", "fr-BE"], from: supported) == "fr-FR")
    #expect(Languages.pick("", preferred: ["en-NO"], from: supported) == "en-US")
    #expect(Languages.pick("", preferred: ["nb-NO"], from: supported) == "en-US")
    #expect(Languages.pick("de-DE", preferred: ["en-US"], from: supported) == "de-DE")
    #expect(Languages.pick("nb-NO", preferred: ["en-US"], from: supported) == nil)
  }

  @Test func keepsDefaultsForWhatItCannotReadInSavedSettings() throws {
    let saved = Data(#"{"shortcutMode":"later","speed":1.25,"language":"de-DE","unknown":true}"#.utf8)
    let settings = try JSONDecoder().decode(VoiceSettings.self, from: saved)
    #expect(settings.shortcutMode == .auto && settings.speed == 1.25 && settings.language == "de-DE" && settings.dictation)
  }

  @Test func asksTheServerToCleanUpAsT3Does() throws {
    var settings = VoiceSettings()
    settings.correctionCue = " scratch that "
    let draft = String(repeating: "a", count: 2000) + String(repeating: "b", count: 2000)
    let request = Cleanup.request(" words ", around: draft, at: 2000, settings: settings)
    #expect(request.transcript == "words")
    #expect(request.draft.text == String(repeating: "a", count: 1024) + String(repeating: "b", count: 1024))
    #expect(request.draft.selection == .init(start: 1024, end: 1024))
    #expect(request.options.speechPostProcessingPrompt == .init(mode: "default", customInstructions: ""))
    #expect(request.options.speechCorrectionWord == "scratch that")
    settings.correctionCue = ""
    let body = try JSONEncoder().encode(Cleanup.request("w", around: "", at: 0, settings: settings))
    #expect(!String(decoding: body, as: UTF8.self).contains("speechCorrectionWord"))
  }
}
