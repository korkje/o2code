import AppKit
import O2Core
import Observation

/// Dictation into the message box: one at a time, from the button or the shortcut.
@Observable final class Dictation {
  enum Phase: Equatable {
    case idle, preparing, listening, finishing, cleaning
    case downloading(Double)
  }

  static let shared = Dictation(mac: VoiceFeature.mac, prefs: .shared, reader: .shared)

  let mac: any SpeechMac
  let prefs: VoicePrefs
  @ObservationIgnored private let reader: Reader
  private(set) var phase = Phase.idle
  private(set) var level = 0.0
  private(set) var since = Date.now
  /// Why it stopped or could not start, until the person has seen it.
  var trouble: Trouble?
  /// T3 ends a recording after five minutes.
  @ObservationIgnored var longest = 5.0 * 60
  /// Stands in for the server's clean-up in tests.
  @ObservationIgnored var cleaner: ((Cleanup.Request) async throws -> String)?

  private struct Session {
    let model: AppModel
    /// Where the words belong, also when the person looks elsewhere meanwhile.
    let place: Destination
    let server: Server?
    let start: String
    let selection: NSRange
    var language = ""
    var live: LiveText?
    /// Final words that wait while an input method is composing.
    var waiting = ""
  }
  @ObservationIgnored private var session: Session?
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var listening: (any Listening)?
  @ObservationIgnored private var cleaning: Task<String, any Error>?
  @ObservationIgnored private var stopsAtOnce = false
  @ObservationIgnored private var escapes: Any?
  @ObservationIgnored private var hold: (code: UInt16, flags: NSEvent.ModifierFlags, began: TimeInterval)?
  @ObservationIgnored private var releases: Any?
  @ObservationIgnored private var resigns: (any NSObjectProtocol)?

  init(mac: any SpeechMac, prefs: VoicePrefs, reader: Reader) {
    self.mac = mac
    self.prefs = prefs
    self.reader = reader
  }

  var isDictating: Bool {
    switch phase {
    case .preparing, .listening, .finishing, .cleaning: true
    case .idle, .downloading: false
    }
  }

  static func hasMessageBox(_ model: AppModel) -> Bool {
    switch model.destination {
    case .thread, .newThread: true
    default: false
    }
  }

  // MARK: Starting and ending

  func start(_ model: AppModel) {
    guard phase == .idle, prefs.settings.dictation, Self.hasMessageBox(model), let place = model.destination else { return }
    let end = model.draft.utf16.count
    session = Session(
      model: model, place: place, server: model.server, start: model.draft,
      selection: MessageBox.field(model)?.selectedRange() ?? NSRange(location: end, length: 0))
    (trouble, stopsAtOnce, level) = (nil, false, 0)
    phase = .preparing
    // The microphone should not hear an answer being read.
    reader.pause()
    watchEscape()
    task = Task { await run() }
  }

  private func run() async {
    do {
      guard await mac.askForMicrophone() else { throw Trouble.refused }
      guard let languages = await mac.languages() else { throw Trouble.unavailable }
      let settings = prefs.settings
      guard let language = Languages.pick(settings.language, preferred: Locale.preferredLanguages, from: languages.supported) else {
        throw Trouble.unsupported(settings.language)
      }
      guard languages.installed.contains(language) else { throw Trouble.needsModel(language) }
      try Task.checkCancellation()
      let listening = try await mac.listen(
        ListenOptions(
          language: language, microphone: settings.microphone, skipsSilence: settings.skipsSilence,
          terms: settings.dictionary.map(\.term)))
      guard !Task.isCancelled, let started = session else { return listening.cancel() }
      self.listening = listening
      session?.language = language
      session?.live = LiveText(draft: started.start, selection: started.selection, language: language)
      (phase, since) = (.listening, .now)
      if stopsAtOnce { stop() }
      let watch = Task {
        while !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(200))
          check()
        }
      }
      defer { watch.cancel() }
      for await heard in listening.heard {
        if Task.isCancelled { return }
        switch heard {
        case .level(let now): level = max(now, level * 0.7)
        case .guess(let words): hear(words, isFinal: false)
        case .words(let words): hear(words, isFinal: true)
        case .failed(let problem):
          trouble = problem
          stop()
        }
      }
      if !Task.isCancelled { await conclude() }
    } catch {
      guard !Task.isCancelled else { return }
      trouble = error as? Trouble ?? .failed(error.localizedDescription)
      end()
    }
  }

  /// Ends the recording. What was said lands in the draft.
  func stop() {
    switch phase {
    case .listening:
      phase = .finishing
      level = 0
      listening?.finish()
    // Let go of the keys before the microphone was open.
    case .preparing: stopsAtOnce = true
    default: break
    }
  }

  /// Ends the recording and waits for the last words, for a message that is about to go. Those that
  /// take too long are left behind.
  func finish(within limit: Duration = .seconds(20)) async {
    stop()
    let end = ContinuousClock.now + limit
    while isDictating, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(40)) }
    if isDictating { halt() }
  }

  /// Ends it and takes back what it wrote.
  func cancel() {
    if case .downloading = phase {
      task?.cancel()
      return end()
    }
    guard isDictating else { return }
    if let draft = draft(), var live = session?.live {
      for change in live.discard(in: draft) { write(change) }
    }
    halt()
  }

  /// Ends it and leaves the draft as it is.
  private func halt() {
    task?.cancel()
    cleaning?.cancel()
    listening?.cancel()
    end()
  }

  private func end() {
    (session, listening, cleaning, task) = (nil, nil, nil, nil)
    (phase, level) = (.idle, 0)
    endHold()
    if let escapes { NSEvent.removeMonitor(escapes) }
    escapes = nil
  }

  private func conclude() async {
    listening = nil
    if trouble == nil, prefs.settings.cleansUp { await clean() }
    if Task.isCancelled { return }
    // Someone who went elsewhere without a word has not asked why nothing came.
    if trouble == nil, session?.live?.hasWritten == false, session?.model.destination == session?.place { trouble = .noSpeech }
    end()
  }

  /// The things that end a recording without a word from the person.
  private func check() {
    guard phase == .listening, let session else { return }
    if let draft = draft() { self.session?.live?.follow(draft) }
    // Sent, or being sent: what was said after this would end up in the next message.
    if self.session?.live?.wasCleared == true || isSending { return halt() }
    if session.model.destination != session.place || Date.now.timeIntervalSince(since) >= longest { stop() }
  }

  private var isSending: Bool {
    guard let session, session.model.destination == session.place else { return false }
    return MessageBox.field(session.model)?.isEditable == false
  }

  // MARK: Words

  private func hear(_ heard: String, isFinal: Bool) {
    guard let language = session?.language, draft() != nil else { return }
    let settings = prefs.settings
    var words = heard
    if settings.removesFillers { words = Words.withoutFillers(words, language: language, cue: settings.correctionCue) }
    words = Words.corrected(words, settings.dictionary)
    if isSending { return halt() }
    if let model = session?.model, model.destination == session?.place, MessageBox.field(model)?.hasMarkedText() == true {
      if isFinal { session?.waiting += words + " " }
      return
    }
    words = (session?.waiting ?? "") + words
    session?.waiting = ""
    guard let draft = draft() else { return }
    let change = session?.live?.hear(words, isFinal: isFinal, in: draft)
    if session?.live?.wasCleared == true { return halt() }
    if let change { write(change) }
  }

  /// The draft the words belong to, or nil when it can't be reached any more.
  private func draft() -> String? {
    guard let session else { return nil }
    if session.model.destination == session.place { return session.model.draft }
    if case .thread(let ref) = session.place { return session.model.sideDraft(ref).text }
    return nil
  }

  private func write(_ change: LiveText.Change) {
    guard let session else { return }
    let model = session.model
    if model.destination == session.place {
      if let field = MessageBox.field(model) {
        MessageBox.apply(change, to: field)
      } else {
        model.draft = LiveText.apply(change, to: model.draft)
      }
    } else if case .thread(let ref) = session.place {
      model.setSideDraft(ref) { $0.text = LiveText.apply(change, to: $0.text) }
    }
  }

  // MARK: Clean-up

  private func clean() async {
    let server = session?.server
    let asked = server.map { server in
      { (request: Cleanup.Request) in try await Cleanup.run(request, at: server.session.server.base, token: server.session.token) }
    }
    guard let run = cleaner ?? asked, let draft = draft(), let dictated = session?.live?.dictated(in: draft),
      !dictated.text.allSatisfy(\.isWhitespace)
    else { return }
    phase = .cleaning
    let without = LiveText.apply(.init(range: dictated.range, text: ""), to: draft)
    let request = Cleanup.request(dictated.text, around: without, at: dictated.range.location, settings: prefs.settings)
    let cleaning = Task { try await run(request) }
    self.cleaning = cleaning
    do {
      let cleaned = try await cleaning.value
      guard !Task.isCancelled, let draft = self.draft(), let change = session?.live?.replace(with: cleaned, in: draft) else { return }
      if !isSending { write(change) }
    } catch {
      // Skipped by the person, so there is nothing to tell.
      if !cleaning.isCancelled { trouble = .notCleaned(error.localizedDescription) }
    }
  }

  func skipCleanup() { cleaning?.cancel() }

  // MARK: Models

  /// Fetches Apple's model for a language. `announces` says so when it is done, by the microphone button.
  func download(_ language: String, announces: Bool = true) {
    guard phase == .idle else { return }
    trouble = nil
    phase = .downloading(0)
    task = Task {
      do {
        try await mac.download(language) { fraction in
          if !Task.isCancelled, case .downloading = self.phase { self.phase = .downloading(fraction) }
        }
        guard !Task.isCancelled else { return }
        end()
        if announces { trouble = .ready(language) }
      } catch {
        guard !Task.isCancelled else { return }
        end()
        trouble = .failed(error.localizedDescription)
      }
    }
  }

  // MARK: Keys

  /// The shortcut: starts, stops, and with a held chord stops when it is let go, as T3 does it.
  func shortcut(_ model: AppModel, event: NSEvent?) {
    let key = event?.type == .keyDown ? event : nil
    if key?.isARepeat == true { return }
    switch phase {
    case .listening: stop()
    case .idle:
      start(model)
      guard let key, phase == .preparing, prefs.settings.shortcutMode != .toggle else { return }
      endHold()
      hold = (key.keyCode, key.modifierFlags.intersection([.command, .shift, .option, .control]), key.timestamp)
      releases = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .flagsChanged]) { [weak self] event in
        self?.released(event)
        return event
      }
      resigns = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.released(nil) }
      }
    default: break
    }
  }

  /// A key or modifier of the held chord came up, or the app lost the keyboard.
  func released(_ event: NSEvent?) {
    guard let hold else { return }
    // macOS can leave out the letter's release while Command is held, so a modifier ends it too.
    if let event, event.type == .keyUp ? event.keyCode != hold.code : event.modifierFlags.isSuperset(of: hold.flags) { return }
    endHold()
    if prefs.settings.shortcutMode == .hold || Self.wasHeld(event?.timestamp ?? ProcessInfo.processInfo.systemUptime, since: hold.began) {
      stop()
    }
  }

  nonisolated static func wasHeld(_ now: TimeInterval, since: TimeInterval) -> Bool { now - since >= 0.3 }

  private func endHold() {
    hold = nil
    if let releases { NSEvent.removeMonitor(releases) }
    if let resigns { NotificationCenter.default.removeObserver(resigns) }
    (releases, resigns) = (nil, nil)
  }

  /// Escape discards, unless something on top of the message box wants it first. Watching from here
  /// comes before the app's shortcuts, where Escape would stop the agent.
  private func watchEscape() {
    escapes = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
        let window = event.window, window.attachedSheet == nil, window.childWindows?.contains(where: \.isVisible) != true
      else { return event }
      if let text = window.firstResponder as? NSTextView, text.isFieldEditor || text.hasMarkedText() { return event }
      cancel()
      return nil
    }
  }
}
