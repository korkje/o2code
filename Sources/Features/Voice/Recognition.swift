import AVFAudio
import Speech

/// Apple's on-device recognition of a stream of sound, whether it comes from a microphone or a file.
nonisolated final class Recognition: @unchecked Sendable {
  /// What sound must be turned into before it goes in.
  let format: AVAudioFormat
  private let analyzer: SpeechAnalyzer
  private let input: AsyncStream<AnalyzerInput>.Continuation
  private let results: Task<Void, Never>

  private init(format: AVAudioFormat, analyzer: SpeechAnalyzer, input: AsyncStream<AnalyzerInput>.Continuation, results: Task<Void, Never>) {
    self.format = format
    self.analyzer = analyzer
    self.input = input
    self.results = results
  }

  static func transcriber(_ language: String) -> SpeechTranscriber {
    SpeechTranscriber(
      locale: Locale(identifier: language), transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
      attributeOptions: [])
  }

  static func start(_ options: ListenOptions, heard: AsyncStream<Heard>.Continuation) async throws -> Recognition {
    let transcriber = transcriber(options.language)
    var modules: [any SpeechModule] = [transcriber]
    // Leaves stretches without speech out, so noise doesn't turn into words.
    if options.skipsSilence { modules.append(SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: false)) }
    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else { throw Trouble.unavailable }
    let analyzer = SpeechAnalyzer(modules: modules)
    let context = AnalysisContext()
    context.contextualStrings[.general] = options.terms
    try await analyzer.setContext(context)
    let (sound, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
    let results = Task {
      do {
        for try await result in transcriber.results {
          let words = String(result.text.characters)
          heard.yield(result.isFinal ? .words(words) : .guess(words))
        }
      } catch is CancellationError {
      } catch {
        heard.yield(.failed(.failed(error.localizedDescription)))
      }
      heard.finish()
    }
    do {
      try await analyzer.start(inputSequence: sound)
    } catch {
      results.cancel()
      throw error
    }
    return Recognition(format: format, analyzer: analyzer, input: input, results: results)
  }

  /// Takes sound that is already in `format`.
  func feed(_ buffer: AVAudioPCMBuffer) { input.yield(AnalyzerInput(buffer: buffer)) }

  /// Waits for the last words.
  func finish() async {
    input.finish()
    do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { await cancel() }
    await results.value
  }

  func cancel() async {
    input.finish()
    await analyzer.cancelAndFinishNow()
    results.cancel()
  }
}

/// Turns sound into the format recognition wants.
nonisolated struct Resampler {
  let target: AVAudioFormat
  private var converter: AVAudioConverter?

  init(to target: AVAudioFormat) { self.target = target }

  mutating func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    if buffer.format == target { return buffer }
    if converter?.inputFormat != buffer.format {
      converter = AVAudioConverter(from: buffer.format, to: target)
      // Priming would hold back the first samples of a live stream.
      converter?.primeMethod = .none
    }
    let frames = AVAudioFrameCount((Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate).rounded(.up)) + 1
    guard let converter, let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: frames) else { return nil }
    nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
    var failure: NSError?
    converter.convert(to: out, error: &failure) { _, status in
      defer { pending = nil }
      status.pointee = pending == nil ? .noDataNow : .haveData
      return pending
    }
    return failure == nil && out.frameLength > 0 ? out : nil
  }

  /// How loud a buffer is, from 0 to 1.
  static func level(_ buffer: AVAudioPCMBuffer) -> Double {
    let count = Int(buffer.frameLength)
    guard count > 0 else { return 0 }
    var sum = 0.0
    if let samples = buffer.int16ChannelData?[0] {
      for index in 0..<count { sum += pow(Double(samples[index]) / 32768, 2) }
    } else if let samples = buffer.floatChannelData?[0] {
      for index in 0..<count { sum += pow(Double(samples[index]), 2) }
    }
    return min(1, (sum / Double(count)).squareRoot() * 8)
  }
}
