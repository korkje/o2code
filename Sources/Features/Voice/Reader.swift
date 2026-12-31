import Observation

/// Reads one answer aloud at a time, sentence by sentence.
@Observable final class Reader {
  static let shared = Reader(mac: VoiceFeature.mac, prefs: .shared)

  private let mac: any SpeechMac
  private let prefs: VoicePrefs
  /// The answer being read.
  private(set) var id: String?
  private(set) var isPaused = false
  private(set) var sentences: [String] = []
  private(set) var index = 0
  /// An answer held nothing to say, such as one that is only code.
  private(set) var hadNothing = false

  init(mac: any SpeechMac, prefs: VoicePrefs) {
    self.mac = mac
    self.prefs = prefs
  }

  var sentence: String { sentences.indices.contains(index) ? sentences[index] : "" }

  /// T3's button: reads an answer, stops the one being read, or goes on after a pause.
  func toggle(_ id: String, _ markdown: String) {
    if self.id != id { read(id, markdown) } else if isPaused { resume() } else { stop() }
  }

  func read(_ id: String, _ markdown: String) {
    stop()
    let sentences = Spoken.sentences(Spoken.text(markdown, skipsCode: prefs.settings.skipsCode))
    hadNothing = sentences.isEmpty
    guard !sentences.isEmpty else { return }
    (self.id, self.sentences) = (id, sentences)
    speak(from: 0)
  }

  func pause() {
    guard id != nil, !isPaused else { return }
    isPaused = true
    mac.pauseSpeech()
  }

  func resume() {
    guard id != nil, isPaused else { return }
    isPaused = false
    mac.resumeSpeech()
  }

  func stop() {
    hadNothing = false
    guard id != nil else { return }
    mac.stopSpeech()
    (id, sentences, index, isPaused) = (nil, [], 0, false)
  }

  /// The new speed counts from the sentence being read.
  func setSpeed(_ speed: Double) {
    prefs.settings.speed = speed
    guard id != nil else { return }
    let wasPaused = isPaused
    speak(from: index)
    if wasPaused { pause() }
  }

  private func speak(from start: Int) {
    (index, isPaused) = (start, false)
    mac.speak(Array(sentences[start...]), voice: prefs.settings.voice, speed: prefs.settings.speed) { [weak self] event in
      guard let self else { return }
      switch event {
      case .began(let piece): index = start + piece
      case .finished: stop()
      }
    }
  }

  /// Apple's voices run about three times as fast above 1× as the number says (T3's appleSystemSpeechRate).
  static func rate(_ speed: Double) -> Double { speed > 1 ? 1 + (min(speed, 4) - 1) / 3 : speed }
}
