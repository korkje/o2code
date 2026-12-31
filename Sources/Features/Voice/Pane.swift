import O2Core
import SwiftUI

/// The Voice settings. They belong to this Mac, as T3 keeps them per device.
struct VoicePane: View {
  @Environment(AppModel.self) private var model
  @State private var languages: Languages?
  @State private var isLooking = true
  @State private var microphones: [Microphone] = []
  @State private var voices: [Voice] = []

  private var prefs: VoicePrefs { .shared }
  private var dictation: Dictation { .shared }

  var body: some View {
    ScrollViewReader { scroll in
      form.task(id: model.foundSetting) {
        guard let found = model.foundSetting else { return }
        // The rows about languages come once the Mac has answered.
        for _ in 0..<20 where isLooking { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(100))
        scroll.scrollTo(found, anchor: .center)
        model.foundSetting = nil
      }
    }
  }

  private var form: some View {
    @Bindable var prefs = prefs
    return Form {
      Section("Dictation") {
        Toggle(isOn: $prefs.settings.dictation) {
          Text("Dictation")
          Text("The microphone in the message box and its shortcut. What you say stays on this Mac.")
        }
        .id("voice.dictation")
      }
      if prefs.settings.dictation {
        recognition($prefs.settings)
        DictionarySection()
        cleanup($prefs.settings)
      }
      readAloud($prefs.settings)
      Section("In T3 Code") {
        LabeledContent {
          Button("Open T3 Code", action: T3App.open)
        } label: {
          Text("Cloud and downloaded speech models")
          Text("Transcription and voices from OpenAI, Grok, OpenRouter, ElevenLabs or a model on a server are set up and used there. O2 Code uses Apple’s speech and no keys.")
        }
      }
    }
    .formStyle(.grouped).scrollContentBackground(.hidden)
    .task { await look() }
    .onChange(of: dictation.phase == .idle) { _, idle in
      if idle { Task { await look() } }
    }
  }

  private func look() async {
    microphones = dictation.mac.microphones
    voices = dictation.mac.voices
    languages = await dictation.mac.languages()
    isLooking = false
  }

  // MARK: Dictation

  @ViewBuilder private func recognition(_ settings: Binding<VoiceSettings>) -> some View {
    let chosen = settings.wrappedValue
    let automatic = languages.flatMap { Languages.pick("", preferred: Locale.preferredLanguages, from: $0.supported) }
    let language = chosen.language.isEmpty ? automatic : chosen.language
    Section("Recognition") {
      LabeledContent("Transcribe with", value: "Apple Speech on this Mac")
      Picker("Language", selection: settings.language) {
        Text(automatic.map { "Automatic – \(Languages.name($0))" } ?? "Automatic").tag("")
        if let languages {
          Divider()
          ForEach(languages.supported.sorted { Languages.name($0) < Languages.name($1) }, id: \.self) { Text(Languages.name($0)).tag($0) }
        }
        if !chosen.language.isEmpty, languages?.supported.contains(chosen.language) != true {
          Text(Languages.name(chosen.language)).tag(chosen.language)
        }
      }
      .id("voice.language")
      model(language)
      Picker("Microphone", selection: microphone(settings)) {
        Text("System Default").tag("")
        Divider()
        ForEach(microphones) { Text($0.name).tag($0.id) }
        if !chosen.microphone.isEmpty, !microphones.contains(where: { $0.id == chosen.microphone }) {
          Text("\(chosen.microphoneName) (not connected)").tag(chosen.microphone)
        }
      }
      .id("voice.microphone")
      if microphones.isEmpty, !isLooking {
        Label("No microphone is connected.", systemImage: "mic.slash").foregroundStyle(.secondary)
      }
      Picker("Dictation shortcut", selection: settings.shortcutMode) {
        ForEach(VoiceSettings.ShortcutMode.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .id("voice.shortcut")
      Toggle(isOn: settings.skipsSilence) {
        Text("Skip silence")
        Text("Stretches without speech are left out, so noise doesn’t turn into words.")
      }
      .id("voice.silence")
      Toggle(isOn: settings.removesFillers) {
        Text("Remove filler words")
        Text("Takes out hesitation sounds such as “um” and “uh”.")
      }
      .id("voice.fillers")
    }
  }

  private func microphone(_ settings: Binding<VoiceSettings>) -> Binding<String> {
    Binding {
      settings.wrappedValue.microphone
    } set: { id in
      settings.wrappedValue.microphone = id
      settings.wrappedValue.microphoneName = microphones.first { $0.id == id }?.name ?? ""
    }
  }

  /// Whether the language's model is here, and the way to get it.
  @ViewBuilder private func model(_ language: String?) -> some View {
    LabeledContent("Model") {
      if case .downloading(let fraction) = dictation.phase {
        ProgressView(value: fraction).frame(width: 140).accessibilityLabel("Download Progress")
        Button("Cancel") { dictation.cancel() }
      } else if let languages, let language {
        if languages.installed.contains(language) {
          Label("On this Mac", systemImage: "checkmark.circle")
        } else if languages.supported.contains(language) {
          Text("Not downloaded")
          Button("Download") { dictation.download(language, announces: false) }.disabled(dictation.phase != .idle)
        } else {
          Text("Not available for \(Languages.name(language))")
        }
      } else if isLooking {
        ProgressView().controlSize(.small)
      } else {
        Text("Apple’s speech recognition doesn’t run on this Mac.")
      }
    }
    .id("voice.model")
    if case .failed(let reason) = dictation.trouble {
      Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
    }
  }

  // MARK: Clean-up

  @ViewBuilder private func cleanup(_ settings: Binding<VoiceSettings>) -> some View {
    Section("Transcript Cleanup") {
      Toggle(isOn: settings.cleansUp) {
        Text("Clean up transcripts")
        Text("Sends the finished transcript and the text around it, never sound, to the server’s text generation model to fix punctuation, numbers and corrections you speak.")
      }
      .id("voice.cleanup")
      if settings.wrappedValue.cleansUp {
        TextField("Correction cue", text: settings.correctionCue, prompt: Text("scratch that"))
          .id("voice.cue")
        TextField("Instructions", text: settings.instructions, prompt: Text("Empty uses T3’s instructions"), axis: .vertical)
          .lineLimit(1...6).id("voice.instructions")
      }
    }
  }

  // MARK: Read aloud

  @ViewBuilder private func readAloud(_ settings: Binding<VoiceSettings>) -> some View {
    let chosen = settings.wrappedValue.voice
    let preferred = Set((Locale.preferredLanguages + ["en"]).map { Locale(identifier: $0).language.languageCode?.identifier })
    let shown = voices.filter { preferred.contains(Locale(identifier: $0.language).language.languageCode?.identifier) || $0.id == chosen }
    Section("Read Aloud") {
      Picker("Voice", selection: settings.voice) {
        Text("Automatic").tag("")
        ForEach(Dictionary(grouping: shown, by: \.language).sorted { $0.key < $1.key }, id: \.key) { language, voices in
          Section(Languages.name(language)) { ForEach(voices) { Text($0.name).tag($0.id) } }
        }
        if !chosen.isEmpty, !voices.contains(where: { $0.id == chosen }) { Text("A voice that is no longer installed").tag(chosen) }
      }
      .id("voice.voice")
      SpeedPicker().id("voice.speed")
      Toggle(isOn: settings.skipsCode) {
        Text("Skip code blocks")
        Text("Read the prose and inline identifiers without narrating fenced code blocks.")
      }
      .id("voice.skipCode")
      LabeledContent("Preview") {
        if Reader.shared.id == Self.sample {
          Button("Stop") { Reader.shared.stop() }
        } else {
          Button("Play Sample") { Reader.shared.read(Self.sample, "This is how answers sound when O2 Code reads them aloud.") }
        }
      }
    }
  }

  private static let sample = "voice.sample"
}

/// The person's own words, and how they tend to be misheard.
private struct DictionarySection: View {
  @State private var term = ""
  @State private var aliases = ""
  @State private var refusal: String?

  private var prefs: VoicePrefs { .shared }

  var body: some View {
    Section {
      ForEach(prefs.settings.dictionary, id: \.term) { word in
        LabeledContent {
          Button("Remove \(word.term)", systemImage: "minus.circle") { prefs.settings.dictionary.removeAll { $0.term == word.term } }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove")
        } label: {
          Text(word.term)
          if !word.aliases.isEmpty { Text("Also heard as \(word.aliases.joined(separator: ", "))") }
        }
      }
      TextField("Word or phrase", text: $term, prompt: Text("Required")).onSubmit(add)
      TextField("Misspellings", text: $aliases, prompt: Text("Separated by commas")).onSubmit(add)
      LabeledContent {
        Button("Add Word", action: add).disabled(term.allSatisfy(\.isWhitespace))
      } label: {
        if let refusal { Label(refusal, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
      }
    } header: {
      Text("Your Dictionary")
    } footer: {
      Text("Names and terms to listen for. A misspelling is replaced by its word.")
    }
    .id("voice.dictionary")
  }

  private func add() {
    switch Words.entry(term, aliases: aliases, in: prefs.settings.dictionary) {
    case .success(let word):
      prefs.settings.dictionary.append(word)
      (term, aliases, refusal) = ("", "", nil)
    case .failure(let failure): refusal = failure.reason
    }
  }
}
