import AppKit
import Observation
import T3Kit

/// Newer versions of O2 Code itself. It is not signed for others yet, so the app builds the new one
/// from GitHub on this Mac, in a copy of the source that is its own, and then takes its place.
@Observable package final class AppUpdate {
  package enum Phase: Equatable {
    case idle
    case downloading
    /// How far the build is, once that is known.
    case building(Double?)
    /// Built, and put in place when the app quits.
    case ready
    case failed(String)
  }

  /// What GitHub has that this app doesn't.
  nonisolated package struct News: Equatable, Sendable {
    package var latest: String
    /// The first line of each change, newest first.
    package var changes: [String]
    package var count: Int
  }

  package static let shared = AppUpdate()

  package private(set) var news: News?
  package private(set) var phase = Phase.idle
  package var isBusy: Bool {
    switch phase {
    case .downloading, .building: true
    default: false
    }
  }

  private static let environment = ProcessInfo.processInfo.environment
  /// A test run says itself what it is and where it may write, and never touches the real app.
  private let commit = AppModel.isStudio ? environment["O2_COMMIT"] : Bundle.main.object(forInfoDictionaryKey: "O2Commit") as? String
  private let app = AppModel.isStudio ? environment["O2_UPDATE_APP"].map { URL(filePath: $0) } : Bundle.main.bundleURL
  private let folder =
    AppModel.isStudio ? environment["O2_UPDATE_DIR"].map { URL(filePath: $0) } : URL.cachesDirectory.appending(path: "no.okal.o2code/update")
  @ObservationIgnored private var process: Process?
  @ObservationIgnored private var isCancelled = false
  private var source: URL? { folder?.appending(path: "source") }
  package var log: URL? { folder?.appending(path: "build.log") }

  package func start() {
    guard commit != nil, !AppModel.isStudio else { return }
    Task {
      while !Task.isCancelled {
        // Without a network it simply looks again later.
        try? await check()
        try? await Task.sleep(for: .seconds(4 * 3600))
      }
    }
  }

  package struct Problem: LocalizedError {
    let text: String
    package var errorDescription: String? { text }
  }

  // MARK: Looking

  package func check() async throws {
    guard let commit else { throw Problem(text: "This copy doesn’t know which version it is. Build it with dev/bundle.sh.") }
    guard !isBusy, phase != .ready else { return }
    let url = URL(string: "https://api.github.com/repos/korkje/o2code/compare/\(commit)...main")!
    let (data, response) = try await URLSession.shared.data(from: url)
    switch (response as? HTTPURLResponse)?.statusCode {
    case 200: news = Self.news(try JSON.parse(String(decoding: data, as: UTF8.self)))
    // Built from a commit that was never pushed, so whoever built it is ahead.
    case 404: news = nil
    default: throw Problem(text: "GitHub didn’t answer. Try again later.")
    }
  }

  /// Nil when there is nothing newer, or when this app has changes GitHub hasn't.
  nonisolated static func news(_ answer: JSON) -> News? {
    guard answer["status"]?.string == "ahead", let commits = answer["commits"]?.array, let latest = commits.last?["sha"]?.string
    else { return nil }
    let changes = commits.reversed().compactMap { $0["commit"]?["message"]?.string?.components(separatedBy: .newlines).first }
    return News(latest: latest, changes: changes, count: answer["ahead_by"]?.int ?? changes.count)
  }

  package func forgetFailure() {
    if case .failed = phase { phase = .idle }
  }

  // MARK: Building

  package func build() async {
    guard !isBusy, phase != .ready, let folder, let source, let log else { return }
    (phase, isCancelled) = (.downloading, false)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data().write(to: log)
      // Asked first, because without the tools `git` puts up a dialog of its own.
      guard try await run("/usr/bin/xcode-select", ["-p"]) == 0 else { throw Problem(text: "Building O2 Code needs Xcode. Install it, then try again.") }
      if !FileManager.default.fileExists(atPath: source.appending(path: ".git").path) {
        // What an interrupted download left behind.
        try? FileManager.default.removeItem(at: source)
        try await git(["clone", "-q", "https://github.com/korkje/o2code.git", source.path])
      }
      try await git(["-C", source.path, "fetch", "-q", "origin", "main"])
      try await git(["-C", source.path, "checkout", "-q", "--force", "--detach", "FETCH_HEAD"])
      phase = .building(nil)
      var first: Double?
      let status = try await run("/bin/bash", [source.appending(path: "dev/bundle.sh").path]) { [weak self] in
        guard let self, let reported = Self.progress($0) else { return }
        // The first numbers come when most of the small steps are done, and the long ones are still ahead.
        let start = min(first ?? reported, 0.99)
        first = start
        let part = max(reported - start, 0) / (1 - start)
        // The build finds more to do as it goes, and a bar that moves back looks broken.
        if case .building(let before?) = phase, before >= part { return }
        phase = .building(part)
      }
      guard status == 0, try await run("/usr/bin/codesign", ["--verify", built(source).path]) == 0 else {
        throw Problem(text: "The new version could not be built.")
      }
      phase = .ready
    } catch {
      phase = isCancelled ? .idle : .failed(error.localizedDescription)
    }
  }

  package func cancel() {
    guard isBusy, let process else { return }
    isCancelled = true
    // The script waits for what it started, so that has to end first. What is built is used the next time.
    Self.signal(["-INT", "-P", "\(process.processIdentifier)"])
    process.terminate()
    // Swift lets its compilers finish what they are at. Those of this build are known by its folder.
    if let source { Self.signal(["-f", "swift-frontend.*\(source.path)/"]) }
  }

  private func built(_ source: URL) -> URL { source.appending(path: "O2 Code.app") }

  private func git(_ arguments: [String]) async throws {
    guard try await run("/usr/bin/git", arguments) == 0 else { throw Problem(text: "The new version could not be downloaded from GitHub.") }
  }

  /// `[12/340] Compiling …`, or `[12 / 340] O2Core` with thin spaces from newer versions of Swift.
  nonisolated static func progress(_ line: String) -> Double? {
    guard let match = line.firstMatch(of: /^\[(\d+)\s*\/\s*(\d+)\]/), let done = Double(match.1), let all = Double(match.2), all > 0 else { return nil }
    return min(done / all, 1)
  }

  /// Runs a program, keeps what it says in the log, and gives its exit status.
  private func run(_ program: String, _ arguments: [String], line: (String) -> Void = { _ in }) async throws -> Int32 {
    guard let log else { return -1 }
    let process = Process()
    process.executableURL = URL(filePath: program)
    process.arguments = arguments
    process.qualityOfService = .utility
    // Our own switches would change what is built, and nobody is there to answer a question from git.
    process.environment = Self.environment.filter { !$0.key.hasPrefix("O2_") }.merging(["GIT_TERMINAL_PROMPT": "0", "NO_COLOR": "1"]) { $1 }
    process.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    let file = try FileHandle(forWritingTo: log)
    defer { try? file.close() }
    try file.seekToEnd()
    if isCancelled { throw CancellationError() }
    try process.run()
    self.process = process
    defer { self.process = nil }
    for try await text in pipe.fileHandleForReading.bytes.lines {
      try file.write(contentsOf: Data((text + "\n").utf8))
      line(text)
    }
    while process.isRunning { try await Task.sleep(for: .milliseconds(50)) }
    return process.terminationStatus
  }

  // MARK: Taking its place

  private static func signal(_ arguments: [String]) {
    let killer = Process()
    killer.executableURL = URL(filePath: "/usr/bin/pkill")
    killer.arguments = arguments
    try? killer.run()
    killer.waitUntilExit()
  }

  @ObservationIgnored private var startsAgain = false

  /// Quits, which puts the new version in place, and starts that. Nothing is replaced before the app
  /// really quits: until then it still reads its own files.
  package func restart() {
    guard phase == .ready, let app else { return }
    guard [app, app.appending(path: "Contents")].allSatisfy({ FileManager.default.isWritableFile(atPath: $0.path) }) else {
      phase = .failed("The new version could not take the place of this one, because \(app.deletingLastPathComponent().path) can’t be changed.")
      return
    }
    // macOS does not let an app quit under an open sheet.
    for window in NSApp.windows { while let sheet = window.attachedSheet { window.endSheet(sheet) } }
    startsAgain = true
    NSApp.terminate(nil)
    // Only when something still kept it from quitting.
    startsAgain = false
  }

  private func openAgain(_ app: URL) {
    let opener = Process()
    opener.executableURL = URL(filePath: "/bin/sh")
    opener.arguments = ["-c", "while /bin/kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$1\"", "\(getpid())", app.path]
    try? opener.run()
  }

  /// A test run says that a build is ready without making one.
  package func pretendBuilt() { if AppModel.isStudio { phase = .ready } }

  /// A version that is ready goes in place when the app quits, so the next start has it.
  package func finish() {
    cancel()
    if phase == .ready { try? install() }
    if startsAgain, let app { openAgain(app) }
  }

  private func install() throws {
    guard let app, let folder, let source else { return }
    try Self.swap(built(source), into: app, keeping: folder.appending(path: "previous.app"))
    (phase, news) = (.idle, nil)
  }

  /// The app's folder itself stays, since the Dock follows a folder that is moved. Only what is in it changes.
  nonisolated static func swap(_ new: URL, into app: URL, keeping previous: URL) throws {
    let files = FileManager.default
    let (contents, fresh, old) = (app.appending(path: "Contents"), app.appending(path: "Contents.new"), previous.appending(path: "Contents"))
    try? files.removeItem(at: fresh)
    try files.copyItem(at: new.appending(path: "Contents"), to: fresh)
    do {
      try? files.removeItem(at: previous)
      try files.createDirectory(at: previous, withIntermediateDirectories: true)
      try files.moveItem(at: contents, to: old)
    } catch {
      try? files.removeItem(at: fresh)
      throw error
    }
    do {
      try files.moveItem(at: fresh, to: contents)
    } catch {
      try? files.moveItem(at: old, to: contents)
      try? files.removeItem(at: fresh)
      throw error
    }
    // The Finder looks at the icon again when the folder is newer.
    try? files.setAttributes([.modificationDate: Date.now], ofItemAtPath: app.path)
  }
}
