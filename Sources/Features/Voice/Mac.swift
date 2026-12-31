import Foundation
import O2Core

/// What only this Mac can do with sound. A test run has a made-up one, so it never opens the
/// microphone, plays anything or makes macOS ask for permission.
protocol SpeechMac: AnyObject {
  var microphones: [Microphone] { get }
  var voices: [Voice] { get }
  /// Asks the person the first time.
  func askForMicrophone() async -> Bool
  func openMicrophoneSettings()
  /// Nil when this Mac has no speech recognition.
  func languages() async -> Languages?
  func download(_ language: String, progress: @escaping (Double) -> Void) async throws
  func listen(_ options: ListenOptions) async throws -> any Listening

  /// Reads the pieces one after another, and tells which one it is on.
  func speak(_ pieces: [String], voice: String, speed: Double, event: @escaping (SpeechEvent) -> Void)
  func pauseSpeech()
  func resumeSpeech()
  func stopSpeech()
}

/// One stretch of listening.
protocol Listening: AnyObject {
  var heard: AsyncStream<Heard> { get }
  /// Stops the microphone. What was said still arrives, and then `heard` ends.
  func finish()
  func cancel()
}

nonisolated enum Heard: Equatable, Sendable {
  /// How loud it is, from 0 to 1.
  case level(Double)
  /// Words that can still change.
  case guess(String)
  /// Words that are final.
  case words(String)
  case failed(Trouble)
}

nonisolated enum SpeechEvent: Equatable, Sendable {
  case began(Int)
  case finished
}

nonisolated struct ListenOptions: Sendable, Equatable {
  var language: String
  var microphone: String
  var skipsSilence: Bool
  /// Words to listen for.
  var terms: [String]
}

nonisolated struct Microphone: Identifiable, Hashable, Sendable {
  var id: String
  var name: String
}

nonisolated struct Voice: Identifiable, Hashable, Sendable {
  var id: String
  var name: String
  var language: String
}

nonisolated struct Languages: Equatable, Sendable {
  var supported: [String]
  /// Those whose model is on this Mac.
  var installed: [String]

  /// The language to dictate in: the chosen one, else the first of the person's languages that
  /// Apple's speech knows, in their region when it can.
  static func pick(_ chosen: String, preferred: [String], from supported: [String]) -> String? {
    func parts(_ id: String) -> (language: String, region: String?) {
      let locale = Locale(identifier: id)
      return (locale.language.languageCode?.identifier ?? id, locale.region?.identifier)
    }
    if !chosen.isEmpty { return supported.contains(chosen) ? chosen : nil }
    for wanted in preferred {
      let want = parts(wanted)
      let same = supported.filter { parts($0).language == want.language }.sorted()
      // Without that region, the language's own country is the likely one.
      let home = want.language == "en" ? "US" : want.language.uppercased()
      if let found = same.first(where: { parts($0).region == want.region }) ?? same.first(where: { parts($0).region == home }) ?? same.first {
        return found
      }
    }
    return supported.contains("en-US") ? "en-US" : supported.sorted().first
  }

  static func name(_ id: String) -> String { Locale(identifier: "en").localizedString(forIdentifier: id) ?? id }
}

/// Why dictation could not start or go on.
nonisolated enum Trouble: Error, Equatable, Sendable {
  case refused, noMicrophone, disconnected, unavailable, noSpeech
  case needsModel(String), ready(String), unsupported(String)
  case failed(String), notCleaned(String)

  var title: String {
    switch self {
    case .refused: "Microphone Access Is Off"
    case .noMicrophone: "No Microphone"
    case .disconnected: "Microphone Disconnected"
    case .unavailable: "Dictation Isn’t Available"
    case .noSpeech: "No Speech Detected"
    case .needsModel: "Download the Speech Model"
    case .ready: "Ready to Dictate"
    case .unsupported: "Language Not Supported"
    case .failed: "Dictation Failed"
    case .notCleaned: "Transcript Cleanup Failed"
    }
  }

  var message: String {
    switch self {
    case .refused: "Allow O2 Code under Privacy & Security, Microphone, then try again."
    case .noMicrophone: "Connect a microphone and try again."
    case .disconnected: "The microphone went away. What was heard until then is in the message."
    case .unavailable: "Apple’s speech recognition doesn’t run on this Mac."
    case .noSpeech: "Nothing was heard. Check which microphone is chosen in Voice settings."
    case .needsModel(let language): "Dictation in \(Languages.name(language)) needs Apple’s speech model, downloaded once to this Mac."
    case .ready(let language): "The \(Languages.name(language)) model is on this Mac."
    case .unsupported(let language):
      "Apple’s speech on this Mac doesn’t know \(Languages.name(language)). Choose another language in Voice settings."
    case .failed(let reason): reason
    case .notCleaned(let reason): "\(reason) The original transcript was added."
    }
  }
}
