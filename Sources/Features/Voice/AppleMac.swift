import AppKit
import AVFoundation
import NaturalLanguage
import Speech

/// The real microphone, recognition and voices.
final class AppleMac: NSObject, SpeechMac, AVSpeechSynthesizerDelegate {
  private lazy var synthesizer: AVSpeechSynthesizer = {
    let synthesizer = AVSpeechSynthesizer()
    synthesizer.delegate = self
    return synthesizer
  }()
  private var spoken: (pieces: [ObjectIdentifier: Int], event: (SpeechEvent) -> Void)?

  private var devices: [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
  }

  var microphones: [Microphone] { devices.map { Microphone(id: $0.uniqueID, name: $0.localizedName) } }

  var voices: [Voice] {
    AVSpeechSynthesisVoice.speechVoices()
      .filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
      .map { Voice(id: $0.identifier, name: $0.quality == .default ? $0.name : "\($0.name) (\($0.quality == .premium ? "Premium" : "Enhanced"))", language: $0.language) }
      .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
  }

  func askForMicrophone() async -> Bool { await AVCaptureDevice.requestAccess(for: .audio) }

  func openMicrophoneSettings() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
  }

  func languages() async -> Languages? {
    guard SpeechTranscriber.isAvailable else { return nil }
    let supported = await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
    let installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
    return Languages(supported: supported.sorted(), installed: installed)
  }

  func download(_ language: String, progress: @escaping (Double) -> Void) async throws {
    guard let request = try await AssetInventory.assetInstallationRequest(supporting: [Recognition.transcriber(language)]) else { return }
    let follow = Task {
      while !Task.isCancelled {
        progress(request.progress.fractionCompleted)
        try? await Task.sleep(for: .milliseconds(200))
      }
    }
    defer { follow.cancel() }
    try await request.downloadAndInstall()
  }

  func listen(_ options: ListenOptions) async throws -> any Listening {
    // The chosen one while it is connected, else the system's, as T3 does.
    guard let device = devices.first(where: { $0.uniqueID == options.microphone }) ?? AVCaptureDevice.default(for: .audio) else {
      throw Trouble.noMicrophone
    }
    let (heard, events) = AsyncStream.makeStream(of: Heard.self)
    let recognition = try await Recognition.start(options, heard: events)
    do {
      let capture = try Capture(device: device, recognition: recognition, events: events)
      await capture.start()
      return MicrophoneListening(heard: heard, capture: capture, recognition: recognition)
    } catch {
      await recognition.cancel()
      throw error
    }
  }

  // MARK: Reading aloud

  func speak(_ pieces: [String], voice: String, speed: Double, event: @escaping (SpeechEvent) -> Void) {
    stopSpeech()
    var chosen = AVSpeechSynthesisVoice(identifier: voice)
    if chosen == nil {
      // A voice for the language the answer is written in.
      let language = NLLanguageRecognizer.dominantLanguage(for: pieces.joined(separator: " "))?.rawValue
      let current = AVSpeechSynthesisVoice.currentLanguageCode()
      if let language, !current.hasPrefix(language) { chosen = AVSpeechSynthesisVoice(language: language) }
    }
    var places: [ObjectIdentifier: Int] = [:]
    let utterances = pieces.enumerated().map { index, piece in
      let utterance = AVSpeechUtterance(string: piece)
      utterance.voice = chosen
      utterance.rate = AVSpeechUtteranceDefaultSpeechRate * Float(Reader.rate(speed))
      places[ObjectIdentifier(utterance)] = index
      return utterance
    }
    spoken = (places, event)
    utterances.forEach(synthesizer.speak)
  }

  func pauseSpeech() { synthesizer.pauseSpeaking(at: .immediate) }
  func resumeSpeech() { synthesizer.continueSpeaking() }

  func stopSpeech() {
    guard spoken != nil else { return }
    spoken = nil
    synthesizer.stopSpeaking(at: .immediate)
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in
      if let index = spoken?.pieces[id] { spoken?.event(.began(index)) }
    }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in
      guard let spoken, spoken.pieces[id] == spoken.pieces.count - 1 else { return }
      self.spoken = nil
      spoken.event(.finished)
    }
  }
}

/// The microphone's sound, on its way to recognition.
private nonisolated final class Capture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
  private let session = AVCaptureSession()
  private let queue = DispatchQueue(label: "o2.dictation")
  private let recognition: Recognition
  private let events: AsyncStream<Heard>.Continuation
  private var resampler: Resampler
  private var watchers: [any NSObjectProtocol] = []

  init(device: AVCaptureDevice, recognition: Recognition, events: AsyncStream<Heard>.Continuation) throws {
    self.recognition = recognition
    self.events = events
    resampler = Resampler(to: recognition.format)
    super.init()
    let input = try AVCaptureDeviceInput(device: device)
    let output = AVCaptureAudioDataOutput()
    guard session.canAddInput(input), session.canAddOutput(output) else { throw Trouble.failed("The microphone could not be opened.") }
    session.addInput(input)
    session.addOutput(output)
    output.setSampleBufferDelegate(self, queue: queue)
    let gone: @Sendable (Notification) -> Void = { _ in events.yield(.failed(.disconnected)) }
    watchers = [
      NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil, using: gone),
      NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil, using: gone),
    ]
  }

  /// Starting and stopping block for a moment.
  @concurrent func start() async { session.startRunning() }

  @concurrent func stop() async {
    session.stopRunning()
    watchers.forEach(NotificationCenter.default.removeObserver)
    // What was on its way is in before this returns.
    queue.sync {}
  }

  func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
    guard let description = CMSampleBufferGetFormatDescription(sample) else { return }
    let format = AVAudioFormat(cmAudioFormatDescription: description)
    let frames = CMSampleBufferGetNumSamples(sample)
    guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
    buffer.frameLength = AVAudioFrameCount(frames)
    guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr,
      let converted = resampler.convert(buffer)
    else { return }
    recognition.feed(converted)
    events.yield(.level(Resampler.level(converted)))
  }
}

private final class MicrophoneListening: Listening {
  let heard: AsyncStream<Heard>
  private let capture: Capture
  private let recognition: Recognition
  private var isOver = false

  init(heard: AsyncStream<Heard>, capture: Capture, recognition: Recognition) {
    self.heard = heard
    self.capture = capture
    self.recognition = recognition
  }

  func finish() {
    guard !isOver else { return }
    isOver = true
    Task {
      await capture.stop()
      await recognition.finish()
    }
  }

  func cancel() {
    isOver = true
    Task {
      await capture.stop()
      await recognition.cancel()
    }
  }
}
