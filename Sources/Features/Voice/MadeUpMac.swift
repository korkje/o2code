/// Stands in for this Mac in a test run or a unit test: it hears what it is told to and makes no sound.
final class MadeUpMac: SpeechMac {
  var microphones = [Microphone(id: "built-in", name: "MacBook Pro Microphone"), Microphone(id: "usb", name: "Desk Microphone")]
  var voices = [
    Voice(id: "made-up.samantha", name: "Samantha", language: "en-US"), Voice(id: "made-up.daniel", name: "Daniel", language: "en-GB"),
    Voice(id: "made-up.nora", name: "Nora", language: "nb-NO"),
  ]
  var allows = true
  var installed = ["en-US", "en-GB"]
  /// How far a download gets before it waits to be told more.
  var downloaded = 0.0
  private(set) var listening: MadeUpListening?
  private(set) var options: ListenOptions?
  private(set) var spoken: [String] = []
  private(set) var speechSpeed = 0.0
  private(set) var isSpeechPaused = false
  private var speech: ((SpeechEvent) -> Void)?

  func askForMicrophone() async -> Bool { allows }
  func openMicrophoneSettings() { print("voice: would open System Settings at Microphone") }

  func languages() async -> Languages? {
    Languages(supported: ["de-DE", "en-GB", "en-US", "fr-FR", "ja-JP"], installed: installed)
  }

  func download(_ language: String, progress: @escaping (Double) -> Void) async throws {
    while downloaded < 1 {
      progress(downloaded)
      try await Task.sleep(for: .milliseconds(50))
    }
    installed.append(language)
  }

  func listen(_ options: ListenOptions) async throws -> any Listening {
    if microphones.isEmpty { throw Trouble.noMicrophone }
    self.options = options
    let listening = MadeUpListening()
    self.listening = listening
    return listening
  }

  /// As the microphone would.
  func hear(_ heard: Heard) { listening?.events.yield(heard) }

  func speak(_ pieces: [String], voice: String, speed: Double, event: @escaping (SpeechEvent) -> Void) {
    spoken = pieces
    speechSpeed = speed
    isSpeechPaused = false
    speech = event
    event(.began(0))
  }

  /// As the voice would, when it moves on.
  func advance(to piece: Int) { speech?(piece < spoken.count ? .began(piece) : .finished) }
  func pauseSpeech() { isSpeechPaused = true }
  func resumeSpeech() { isSpeechPaused = false }
  func stopSpeech() { (speech, spoken) = (nil, []) }
}

final class MadeUpListening: Listening {
  let heard: AsyncStream<Heard>
  let events: AsyncStream<Heard>.Continuation
  /// The words still to come when the microphone stops.
  var last: String?
  private(set) var isCancelled = false

  init() { (heard, events) = AsyncStream.makeStream(of: Heard.self) }

  func finish() {
    if let last { events.yield(.words(last)) }
    events.finish()
  }

  func cancel() {
    isCancelled = true
    events.finish()
  }
}
