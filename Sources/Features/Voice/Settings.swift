import Foundation
import O2Core
import Observation

/// What this Mac remembers about voice. T3 keeps the same things per device.
nonisolated struct VoiceSettings: Codable, Equatable, Sendable {
  /// T3's three ways the dictation shortcut can work.
  enum ShortcutMode: String, Codable, CaseIterable, Sendable {
    case auto, hold, toggle
    var title: String {
      switch self {
      case .auto: "Tap to toggle, hold to talk"
      case .hold: "Record while held"
      case .toggle: "Tap to start, tap to stop"
      }
    }
  }

  var dictation = true
  /// A language as `en-US`. Empty follows the Mac's languages.
  var language = ""
  /// A microphone's id. Empty is the system's default.
  var microphone = ""
  var microphoneName = ""
  var shortcutMode = ShortcutMode.auto
  var skipsSilence = true
  var removesFillers = true
  var dictionary: [DictionaryWord] = []
  var cleansUp = false
  var correctionCue = ""
  /// Empty uses T3's instructions.
  var instructions = ""
  /// A voice's id. Empty picks one for the language of the answer.
  var voice = ""
  var speed = 1.0
  var skipsCode = true

  static let speeds = [0.75, 1, 1.25, 1.5]

  init() {}

  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    func read<Value: Decodable>(_ key: CodingKeys, _ value: inout Value) {
      // What an older or newer version wrote differently keeps its default.
      if let saved = try? values.decodeIfPresent(Value.self, forKey: key) { value = saved }
    }
    read(.dictation, &dictation)
    read(.language, &language)
    read(.microphone, &microphone)
    read(.microphoneName, &microphoneName)
    read(.shortcutMode, &shortcutMode)
    read(.skipsSilence, &skipsSilence)
    read(.removesFillers, &removesFillers)
    read(.dictionary, &dictionary)
    read(.cleansUp, &cleansUp)
    read(.correctionCue, &correctionCue)
    read(.instructions, &instructions)
    read(.voice, &voice)
    read(.speed, &speed)
    read(.skipsCode, &skipsCode)
  }
}

@Observable final class VoicePrefs {
  static let shared = VoicePrefs()

  /// A test run starts from the defaults and writes nothing.
  private let isKept: Bool
  var settings: VoiceSettings {
    didSet {
      if isKept, settings != oldValue { UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: "voice") }
    }
  }

  init(isKept: Bool = !AppModel.isStudio) {
    self.isKept = isKept
    let saved = isKept ? UserDefaults.standard.data(forKey: "voice") : nil
    settings = saved.flatMap { try? JSONDecoder().decode(VoiceSettings.self, from: $0) } ?? VoiceSettings()
  }
}
