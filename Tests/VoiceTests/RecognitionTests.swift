import AVFAudio
import Foundation
import Speech
import Testing

@testable import Voice

/// Run by hand: Apple's recognition on a sound file, so no microphone and no sound. Needs the English
/// model on this Mac and downloads nothing.
///
///   say -o .dev/Voice/words.aiff "Add a test for the sync queue."
///   O2_SPEECH_FILE="$PWD/.dev/Voice/words.aiff" dev/feature.sh Voice test --filter RecognitionTests
@Suite struct RecognitionTests {
  nonisolated static let path = ProcessInfo.processInfo.environment["O2_SPEECH_FILE"]

  @Test(.enabled(if: path != nil), arguments: [true, false])
  func transcribesASoundFile(skipsSilence: Bool) async throws {
    let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
    try #require(installed.contains("en-US"), "The English model is not on this Mac")
    let file = try AVAudioFile(forReading: URL(filePath: Self.path!))
    let (heard, events) = AsyncStream.makeStream(of: Heard.self)
    let options = ListenOptions(language: "en-US", microphone: "", skipsSilence: skipsSilence, terms: ["O2 Code"])
    let recognition = try await Recognition.start(options, heard: events)
    var resampler = Resampler(to: recognition.format)
    var loudest = 0.0
    while file.framePosition < file.length {
      let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096))
      try file.read(into: buffer)
      let made = resampler.convert(buffer)
      let converted = try #require(made)
      loudest = max(loudest, Resampler.level(converted))
      recognition.feed(converted)
    }
    await recognition.finish()
    var (words, guesses) = ("", 0)
    for await result in heard {
      if case .words(let final) = result { words += final }
      if case .guess = result { guesses += 1 }
    }
    print("heard \(words.debugDescription) after \(guesses) guesses, loudest level \(loudest)")
    #expect(!words.isEmpty)
    #expect(loudest > 0.2)
  }
}
