// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "o2code",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "O2Code", targets: ["O2Code"]),
    .executable(name: "o2probe", targets: ["o2probe"]),
  ],
  targets: [
    // The T3 protocol: pairing, RPC, and the shell and thread state folds. No UI.
    .target(name: "T3Kit"),
    // The Mac app.
    .executableTarget(name: "O2Code", dependencies: ["T3Kit"], resources: [.copy("Resources")], swiftSettings: [.defaultIsolation(MainActor.self)]),
    // Command line client over the same library, for checks against a live server.
    .executableTarget(name: "o2probe", dependencies: ["T3Kit"]),
    .testTarget(name: "T3KitTests", dependencies: ["T3Kit"], resources: [.copy("Fixtures")]),
  ]
)
