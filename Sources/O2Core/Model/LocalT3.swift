import Foundation

/// The T3 Code on this Mac. Its command line tool can make a pairing link for whoever is signed
/// in to the Mac, which saves the person from copying one.
package enum LocalT3 {
  private static let tool = URL.homeDirectory.appending(path: ".t3/bin/t3")

  package static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: tool.path) }

  package static func isLoopback(_ url: URL) -> Bool { ["127.0.0.1", "localhost", "[::1]", "::1"].contains(url.host() ?? "") }

  package struct Failure: LocalizedError {
    package var errorDescription: String? { "T3 Code on this Mac didn’t answer. Open T3 Code and try again." }
  }

  package static func pairingLink() async throws -> String {
    var arguments = ["pair", "--label", "O2 Code"]
    // Lets checks use the development server instead of the real one.
    if let home = ProcessInfo.processInfo.environment["O2_T3_HOME"] { arguments += ["--base-dir", home] }
    let output = try await run(arguments)
    guard let link = output.firstMatch(of: /https?:\/\/\S+[#?&]token=[A-Za-z0-9_\-]+/) else { throw Failure() }
    return String(link.output)
  }

  @concurrent private static func run(_ arguments: [String]) async throws -> String {
    let process = Process()
    process.executableURL = await tool
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
    // It answers in a second or two. One that hangs must not keep the button waiting forever.
    let limit = Task {
      try await Task.sleep(for: .seconds(20))
      process.terminate()
    }
    defer { limit.cancel() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
  }
}
