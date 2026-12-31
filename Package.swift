// swift-tools-version: 6.2
import Foundation
import PackageDescription

/// The parts of the app that build on their own, in Sources/Features. `O2_ONLY=Files,Git` builds the
/// app with just those, so work on one part never waits for another. See AGENTS.md.
let features = [
  "Composer", "Files", "Terminal", "Git", "PullRequests", "Usage", "Preferences", "Palette",
  "Issues", "Browser", "Workflows", "Agents", "Voice", "Visuals", "Handoff",
]
let chosen = ProcessInfo.processInfo.environment["O2_ONLY"].map { $0.split(separator: ",").map(String.init) } ?? features
let outside: [String: [Target.Dependency]] = ["Terminal": [.product(name: "SwiftTerm", package: "SwiftTerm")]]
let onMain: [SwiftSetting] = [.defaultIsolation(MainActor.self)]

let package = Package(
  name: "o2code",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "O2Code", targets: ["O2Code"]),
    .executable(name: "o2probe", targets: ["o2probe"]),
  ],
  // A terminal emulator is years of work, and this one is what other Mac apps use.
  dependencies: chosen.contains("Terminal") ? [.package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.99.6")] : [],
  targets: [
    // The T3 protocol: pairing, RPC, and the shell and thread state folds. No UI.
    .target(name: "T3Kit"),
    // What every part of the app shares: the model, the places a feature can show itself, and the look.
    .target(name: "O2Core", dependencies: ["T3Kit"], resources: [.copy("Resources")], swiftSettings: onMain),
    // The Mac app: the window, the sidebar and the thread.
    .executableTarget(
      name: "O2Code", dependencies: ["T3Kit", "O2Core"] + chosen.map { .byName(name: $0) },
      swiftSettings: onMain + chosen.map { .define("HAS_\($0.uppercased())") }),
    // Command line client over the same library, for checks against a live server.
    .executableTarget(name: "o2probe", dependencies: ["T3Kit"]),
    .testTarget(name: "T3KitTests", dependencies: ["T3Kit"], resources: [.copy("Fixtures")]),
    .testTarget(name: "O2CoreTests", dependencies: ["T3Kit", "O2Core"], swiftSettings: onMain),
  ]
    + chosen.map { .target(name: $0, dependencies: ["T3Kit", "O2Core"] + (outside[$0] ?? []), path: "Sources/Features/\($0)", swiftSettings: onMain) }
    + chosen.filter { FileManager.default.fileExists(atPath: "\(Context.packageDirectory)/Tests/\($0)Tests") }
    .map { .testTarget(name: "\($0)Tests", dependencies: ["T3Kit", "O2Core", .byName(name: $0)], swiftSettings: onMain) }
)
