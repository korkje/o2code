import Foundation
import O2Core
import Observation
import T3Kit

/// A web server running on a thread's machine, as T3 finds it.
struct LocalServer: Identifiable, Equatable {
  var host: String
  var port: Int
  var url: String
  var processName: String?
  var pid: Int?
  /// The thread whose terminal or agent started it.
  var threadId: String?
  var isFromTerminal = false
  /// From an action of the project rather than only found running.
  var isConfigured = false

  var id: String { "\(host):\(port)" }

  init?(_ json: JSON) {
    guard let host = json["host"]?.string, let port = json["port"]?.int, let url = json["url"]?.string else { return nil }
    self.host = host
    self.port = port
    self.url = url
    processName = json["processName"]?.string
    pid = json["pid"]?.int
    let terminal = json["terminal"]?["threadId"]?.string
    isFromTerminal = terminal != nil
    threadId = terminal ?? json["agent"]?["threadId"]?.string
  }

  private static func key(_ host: String, _ port: Int) -> String {
    let loopback = ["localhost", "127.0.0.1", "0.0.0.0", "::1", "[::1]"].contains(host.lowercased())
    return "\(loopback ? "loopback" : host.lowercased()):\(port)"
  }

  /// Puts the servers the project's actions name first, then by port (useDiscoveredLocalServers.ts).
  static func merge(_ found: [LocalServer], configured: [String], isProbing: Bool) -> [LocalServer] {
    var named: [String: String] = [:]
    for url in configured {
      guard let parsed = WebURL(url), ["localhost", "127.0.0.1", "0.0.0.0", "[::1]"].contains(parsed.hostname) else { continue }
      let key = key(parsed.hostname, parsed.effectivePort)
      if named[key] == nil { named[key] = parsed.href }
    }
    return found.map { server in
      var server = server
      if let url = named[key(server.host, server.port)] {
        server.isConfigured = true
        if !isProbing { server.url = url }
      }
      return server
    }
    .sorted { $0.isConfigured != $1.isConfigured ? $0.isConfigured : $0.port < $1.port }
  }
}

/// The addresses a project's actions say they serve, resolved as T3 resolves the actions.
enum PreviewURLs {
  static func list(settings: JSON, projectId: String, ownScripts: [JSON]) -> [String] {
    func scripts(_ json: JSON?) -> [JSON]? { json?.array }
    let shared = scripts(settings["defaultProjectScripts"]) ?? []
    let chosen: [JSON]
    if let own = scripts(settings["projectSettingsOverrides"]?[projectId]?["defaultProjectScripts"]) {
      chosen = own
    } else if settings["projectSettingsFolded"]?.bool == true {
      chosen = shared
    } else if let legacy = settings["projectScriptOverrides"]?[projectId] {
      chosen = legacy.array ?? shared
    } else {
      chosen = ownScripts.isEmpty ? shared : ownScripts
    }
    return Array(chosen.compactMap { $0["previewUrl"]?.string }.filter { !$0.isEmpty }.prefix(32))
  }
}

/// The list for the start page, followed while it is on screen.
@Observable final class LocalServers {
  private(set) var servers: [LocalServer]?
  private(set) var failure: String?

  func follow(_ server: Server, projectId: String?) async {
    servers = nil
    failure = nil
    guard let connection = server.connection else { return }
    let configured = PreviewURLs.list(
      settings: server.settings, projectId: projectId ?? "", ownScripts: await Self.ownScripts(connection, projectId: projectId))
    let payload: JSON = configured.isEmpty ? [:] : ["configuredUrls": .array(configured.map(JSON.string))]
    do {
      try await connection.stream("subscribeDiscoveredLocalServers", payload) { events in
        guard let event = events.last else { return }
        let found = (event["servers"]?.array ?? []).compactMap(LocalServer.init)
        servers = LocalServer.merge(found, configured: configured, isProbing: event["configuredUrlProbing"]?.bool == true)
        Forwards.shared.offer(found.map(\.port), on: server)
      }
    } catch is CancellationError {
    } catch {
      failure = error.localizedDescription
    }
  }

  /// The app's project list leaves actions out, so one snapshot of the server's is read for them.
  private static func ownScripts(_ connection: Connection, projectId: String?) async -> [JSON] {
    guard let projectId else { return [] }
    struct Found: Error { let scripts: [JSON] }
    do {
      try await connection.stream("orchestration.subscribeShell", [:]) { items in
        for item in items {
          guard let projects = item["snapshot"]?["projects"]?.array else { continue }
          throw Found(scripts: projects.first { $0["id"]?.string == projectId }?["scripts"]?.array ?? [])
        }
      }
    } catch let found as Found {
      return found.scripts
    } catch {}
    return []
  }
}
