import Foundation
import Testing

@testable import Voice

/// T3's `resolveTranscriptCommit` cases (controller.test.ts).
@Suite struct SpacingTests {
  private func commit(_ spoken: String, at place: NSRange, in draft: String, _ language: String) -> String {
    var live = LiveText(draft: draft, selection: place, language: language)
    let change = live.hear(spoken, isFinal: true, in: draft)
    return change.map { LiveText.apply($0, to: draft) } ?? draft
  }

  @Test(arguments: [
    ("Hello", "world", "Hello world"), ("Привет", "мир", "Привет мир"), ("Γεια", "σου", "Γεια σου"), ("שלום", "עולם", "שלום עולם"),
    ("코드를", "검토해 주세요", "코드를 검토해 주세요"), ("আগে", "কোড দেখো", "আগে কোড দেখো"), ("पहले", "कोड देखो", "पहले कोड देखो"),
    ("मैं ठीक हूँ।", "आप कैसे हैं", "मैं ठीक हूँ। आप कैसे हैं"), ("مرحبا", "كيف حالك", "مرحبا كيف حالك"),
    ("كيف حالك؟", "أنا بخير", "كيف حالك؟ أنا بخير"), ("你好", "世界", "你好世界"),
  ])
  func keepsScriptBoundariesWithAnAutodetectedLanguage(text: String, spoken: String, expected: String) {
    #expect(commit(spoken, at: NSRange(location: text.utf16.count, length: 0), in: text, "auto") == expected)
  }

  @Test(arguments: [
    ("코드를", 3, "검토해 주세요", "ko_KR", "코드를 검토해 주세요"), ("мир", 0, "Привет", "auto", "Привет мир"),
    ("σου", 0, "Γεια", "auto", "Γεια σου"), ("עולם", 0, "שלום", "auto", "שלום עולם"), ("רב־", 3, "לשוני", "auto", "רב־לשוני"),
    ("לשוני", 0, "רב־", "auto", "רב־לשוני"), ("검토해 주세요", 0, "코드를", "auto", "코드를 검토해 주세요"),
    ("Änderungen", 0, "Weitere", "de_DE", "Weitere Änderungen"), ("কোডটা", 0, "আগে", "auto", "আগে কোডটা"),
    ("कोड देखो", 0, "पहले", "auto", "पहले कोड देखो"), ("श्लोक॥", 6, "अगला", "hi-IN", "श्लोक॥ अगला"),
    ("كيف حالك", 0, "مرحبا", "auto", "مرحبا كيف حالك"), ("ٹھیک ہے۔", 8, "آپ کیسے ہیں", "ur-PK", "ٹھیک ہے۔ آپ کیسے ہیں"),
    ("ٹھیک ۔", 5, "تھا", "auto", "ٹھیک تھا۔"), ("ٹھیک ہے", 7, "۔", "auto", "ٹھیک ہے۔"),
    ("آپ کیسے ہیں", 0, "ٹھیک ہے۔", "auto", "ٹھیک ہے۔ آپ کیسے ہیں"), ("50٪", 3, "من الملفات", "auto", "50٪ من الملفات"),
    ("He said “hi”", 12, "then", "en-US", "He said “hi” then"), ("He said “hi”", 12, ".", "en-US", "He said “hi”."),
    ("Han sa: ”", 9, "hej", "sv-SE", "Han sa: ”hej"), ("Wait…", 5, "then", "auto", "Wait… then"),
    ("“hi”", 0, "then", "auto", "then “hi”"), ("«bonjour»", 9, "puis", "fr-FR", "«bonjour» puis"),
    ("«bonjour»", 0, "puis", "auto", "puis «bonjour»"), ("Il dit «", 8, "bonjour", "fr-FR", "Il dit « bonjour"),
    ("Han sagde »", 11, "hej", "da-DK", "Han sagde »hej"), ("„Hallo “", 7, "Welt", "de-DE", "„Hallo Welt“"),
    ("修正キャッシュ", 7, "テストも", "ja-JP", "修正キャッシュテストも"),
  ])
  func insertsAtACaretWithTheLanguagesSpacing(text: String, caret: Int, spoken: String, language: String, expected: String) {
    #expect(commit(spoken, at: NSRange(location: caret, length: 0), in: text, language) == expected)
  }

  @Test(arguments: [
    (NSRange(location: 6, length: 5), "hello [cite]world", "hello [cite]world new text"),
    (NSRange(location: 6, length: 0), "hello [cite] world", "hello [cite] new text world"),
  ])
  func keepsTextInsertedWhileRecording(selection: NSRange, current: String, expected: String) {
    var live = LiveText(draft: "hello world", selection: selection, language: "en-US")
    let change = live.hear("new text", isFinal: true, in: current)
    #expect(change.map { LiveText.apply($0, to: current) } == expected)
  }

  @Test func keepsTheDraftWhenAllOfItWasSelected() {
    let text = "first dictation. second dictation."
    let result = commit("third dictation", at: NSRange(location: 0, length: text.utf16.count), in: text, "en-US")
    #expect(result == text + " third dictation")
  }
}

@Suite struct FillerWordTests {
  @Test func takesOutTheLanguagesHesitations() {
    #expect(Words.withoutFillers("Hm, Dr. Bo\u{308}hm", language: "de-DE") == "Dr. Bo\u{308}hm")
    #expect(Words.withoutFillers("Uh, Make it red, um, blue.", language: "en-US") == "Make it red, blue.")
    #expect(Words.withoutFillers("I think, uh.", language: "en") == "I think.")
    #expect(Words.withoutFillers("Ask hmm.ai about it", language: "en") == "Ask hmm.ai about it")
    // German "um" is a word.
    #expect(Words.withoutFillers("Es geht um Geld", language: "de") == "Es geht um Geld")
  }

  @Test func keepsTheCorrectionCue() {
    #expect(Words.withoutFillers("Make it red, um, blue.", language: "en", cue: "um") == "Make it red, um, blue.")
  }
}

@Suite struct DictionaryTests {
  private let words = [DictionaryWord(term: "O2 Code", aliases: ["oh two code"]), DictionaryWord(term: "Kubernetes", aliases: [])]

  @Test func spellsAliasesAndCaseThePersonsWay() {
    #expect(Words.corrected("open oh  two code and kubernetes", words) == "open O2 Code and Kubernetes")
    #expect(Words.corrected("kuberneteses", words) == "kuberneteses")
    #expect(Words.corrected("nothing", []) == "nothing")
  }

  @Test func refusesWhatT3WouldRefuse() {
    #expect((try? Words.entry("  Harbor  ", aliases: "harbour, , har bor", in: words).get()) == DictionaryWord(term: "Harbor", aliases: ["harbour", "har bor"]))
    func reason(_ term: String, _ aliases: String = "") -> String? {
      if case .failure(let refusal) = Words.entry(term, aliases: aliases, in: words) { refusal.reason } else { nil }
    }
    #expect(reason(" ") == "Write a word or phrase.")
    #expect(reason("kubernetes") == "“kubernetes” is in the dictionary already.")
    #expect(reason("x", "Oh Two Code") == "“Oh Two Code” is in the dictionary already.")
    #expect(reason(String(repeating: "a", count: 51)) == "A word can be 50 characters long.")
    #expect(reason("x", "a,b,c,d,e,f,g,h,i") == "A word can have 8 misspellings.")
  }
}
