import Foundation
import T3Kit

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = Array(CommandLine.arguments.dropFirst())
let sessionFile = URL(filePath: ProcessInfo.processInfo.environment["O2_SESSION"] ?? ".dev/session")

if arguments.first == "pair" {
  let session = try await Pairing.pair(link: arguments[1], clientName: "o2probe")
  try JSONEncoder().encode(session).write(to: sessionFile, options: [.atomic])
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sessionFile.path)
  print("paired with \(session.server.base)")
  exit(0)
}

let session = try JSONDecoder().decode(Session.self, from: Data(contentsOf: sessionFile))
let connection = Connection(session: session)
connection.open()

switch arguments.first {
case "call":
  print(try await connection.call(arguments[1], arguments.count > 2 ? JSON.parse(arguments[2]) : [:]).serialized())
case "stream":
  // stream <method> <payload> <seconds>: one line per value.
  let seconds = Double(arguments[3]) ?? 5
  Task { try? await Task.sleep(for: .seconds(seconds)); exit(0) }
  try await connection.stream(arguments[1], JSON.parse(arguments[2])) { for value in $0 { print(value.serialized()) } }
default:
  print("usage: o2probe pair <link> | call <method> [json] | stream <method> <json> <seconds>")
}
