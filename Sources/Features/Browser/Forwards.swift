import Foundation
import Network
import O2Core
import Synchronization
import T3Kit

/// Brings localhost of another machine here, over T3's preview tunnel (docs/user/remote-access.md).
///
/// T3 Code on the desktop sends its browser's loopback traffic through a proxy of its own. WebKit
/// never sends localhost through a proxy, so this does what T3 does for port forwarding instead:
/// it listens on this Mac, under the same port number when that is free.
@Observable final class Forwards {
  static let shared = Forwards()

  nonisolated enum Failure: LocalizedError, Equatable {
    case tunnelOff
    case nothingListening(Int)
    case refused(Int)
    case unavailable(String)

    var errorDescription: String? {
      switch self {
      case .tunnelOff: "Reaching its local servers from here is turned off on that machine."
      case .nothingListening(let port): "Nothing is running on port \(port) there."
      case .refused(let port): "Port \(port) there belongs to T3 itself and isn’t carried."
      case .unavailable(let reason): reason
      }
    }
  }

  private struct Machine {
    var isThisMac: Bool?
    /// Listeners by the port there.
    var ports: [Int: Listener] = [:]
  }

  private var machines: [Server.ID: Machine] = [:]
  /// Set by dev/studio.sh to try this against a server on this Mac.
  var treatsAllAsRemote = false

  private func isRemote(_ server: Server) -> Bool { treatsAllAsRemote || !server.isThisMac }

  /// The ports carried for a machine: theirs, and the one they are under here.
  func carried(_ server: Server.ID) -> [(there: Int, here: Int)] {
    (machines[server]?.ports ?? [:]).map { ($0.key, $0.value.port) }.sorted { $0.0 < $1.0 }
  }

  /// Whether loading this address as it stands would reach the wrong machine's localhost.
  func needsCarrying(_ url: WebURL, on server: Server) -> Bool {
    guard isRemote(server), Hosts.isThisMachine(url.hostname), machines[server.id]?.isThisMac != true else { return false }
    return !carried(server.id).contains { $0.here == url.effectivePort }
  }

  /// Where to load `url`, which names localhost as the thread's machine sees it. Starts carrying
  /// the port when the machine is another one.
  func address(for url: WebURL, on server: Server?) async throws -> WebURL {
    guard let server, isRemote(server), Hosts.isThisMachine(url.hostname) else { return url }
    // Paired by a network address, this Mac can still be the machine.
    if machines[server.id]?.isThisMac == nil {
      machines[server.id, default: Machine()].isThisMac = treatsAllAsRemote ? false : try await Tunnel(server.session).leadsHere()
    }
    if machines[server.id]?.isThisMac == true { return url }
    let there = url.effectivePort
    try await Tunnel(server.session).check(there)
    var listener = machines[server.id]?.ports[there]
    if listener == nil {
      listener = try await Listener.start(there, tunnel: Tunnel(server.session))
      // Another load may have got there first.
      if let first = machines[server.id]?.ports[there] {
        listener?.stop()
        listener = first
      } else {
        machines[server.id, default: Machine()].ports[there] = listener
      }
    }
    var here = url
    if listener!.port != there {
      here.hostname = "localhost"
      here.port = listener!.port
    }
    return here
  }

  /// The address as the other machine knows it, for the address field and history.
  func logical(_ url: String, on server: Server.ID?) -> String {
    guard let server, var parsed = WebURL(url), Hosts.isThisMachine(parsed.hostname),
      let pair = carried(server).first(where: { $0.here == parsed.effectivePort }), pair.there != pair.here
    else { return url }
    parsed.port = pair.there == (parsed.scheme == "https" ? 443 : 80) ? nil : pair.there
    return parsed.href
  }

  /// A page of a carried machine also calls its other servers, so those found running are carried
  /// too, where the same number is free here.
  func offer(_ ports: [Int], on server: Server) {
    guard machines[server.id]?.ports.isEmpty == false else { return }
    for port in ports where machines[server.id]?.ports[port] == nil {
      Task {
        guard let listener = try? await Listener.start(port, tunnel: Tunnel(server.session)) else { return }
        guard listener.port == port, machines[server.id] != nil, machines[server.id]?.ports[port] == nil else { return listener.stop() }
        machines[server.id]!.ports[port] = listener
      }
    }
  }

  /// Carries a port of another machine here until it is stopped.
  func canForward(on server: Server) -> Bool { isRemote(server) && machines[server.id]?.isThisMac != true }

  func stop(port there: Int, on server: Server.ID) {
    machines[server]?.ports.removeValue(forKey: there)?.stop()
  }

  func stop(_ server: Server.ID) {
    for listener in machines[server]?.ports.values ?? [:].values { listener.stop() }
    machines[server] = nil
  }
}

/// T3's tunnel: one WebSocket carries one TCP connection to a port on the server's loopback.
nonisolated struct Tunnel: Sendable {
  let base: URL
  let token: String

  init(_ session: Session) {
    base = session.server.base
    token = session.token
  }

  func request(_ port: Int) -> URLRequest {
    var parts = URLComponents(url: base.appending(path: "api/preview/tunnel"), resolvingAgainstBaseURL: false)!
    parts.scheme = base.scheme == "https" ? "wss" : "ws"
    parts.queryItems = [URLQueryItem(name: "port", value: String(port))]
    var request = URLRequest(url: parts.url!)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 15
    return request
  }

  /// Throws what stands between here and that port.
  func check(_ port: Int) async throws {
    let socket = URLSession.shared.webSocketTask(with: request(port))
    socket.resume()
    defer { socket.cancel(with: .goingAway, reason: nil) }
    let error: Error? = await withCheckedContinuation { continuation in
      let answered = Mutex(false)
      socket.sendPing { error in
        if answered.withLock({ done in defer { done = true }; return !done }) { continuation.resume(returning: error) }
      }
    }
    guard let error else { return }
    let response = socket.response as? HTTPURLResponse
    if response?.value(forHTTPHeaderField: "x-t3-tunnel-disabled") != nil { throw Forwards.Failure.tunnelOff }
    if response?.value(forHTTPHeaderField: "x-t3-tunnel-port-refused") != nil {
      throw response?.statusCode == 404 ? Forwards.Failure.nothingListening(port) : Forwards.Failure.refused(port)
    }
    switch response?.statusCode {
    case 401, 403: throw Forwards.Failure.unavailable("This pairing may not reach local servers there. Pair again with full access.")
    case .some: throw Forwards.Failure.unavailable("That machine’s T3 is too old to carry local servers here.")
    case nil: throw Forwards.Failure.unavailable("The other machine didn’t answer: \(error.localizedDescription)")
    }
  }

  /// Whether the server's loopback is this Mac's: a number sent through the tunnel arrives here.
  func leadsHere() async throws -> Bool {
    let nonce = Data(UUID().uuidString.utf8)
    let arrived = Mutex(false)
    let queue = DispatchQueue(label: "o2code.browser.probe")
    let listener = try await Listener.open(on: "127.0.0.1", port: 0, queue: queue) { connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: nonce.count, maximumLength: nonce.count) { data, _, _, _ in
        if data == nonce { arrived.withLock { $0 = true } }
        connection.cancel()
      }
    }
    defer { listener.cancel() }
    guard let port = listener.port.map({ Int($0.rawValue) }) else { return false }
    do { try await check(port) } catch let failure as Forwards.Failure {
      if case .nothingListening = failure { return false }
      throw failure
    }
    let socket = URLSession.shared.webSocketTask(with: request(port))
    socket.resume()
    defer { socket.cancel(with: .goingAway, reason: nil) }
    try? await socket.send(.data(nonce))
    for _ in 0..<40 where !arrived.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(50)) }
    return arrived.withLock { $0 }
  }
}

/// The ports on this Mac's loopback that lead to one port elsewhere.
nonisolated final class Listener: Sendable {
  let port: Int
  private let listeners: [NWListener]
  private let open: Mutex<[ObjectIdentifier: (NWConnection, URLSessionWebSocketTask)]>

  private init(port: Int, listeners: [NWListener]) {
    self.port = port
    self.listeners = listeners
    self.open = Mutex([:])
  }

  func stop() {
    listeners.forEach { $0.cancel() }
    for (connection, socket) in open.withLock({ open in defer { open = [:] }; return Array(open.values) }) {
      connection.cancel()
      socket.cancel(with: .goingAway, reason: nil)
    }
  }

  static func start(_ there: Int, tunnel: Tunnel) async throws -> Listener {
    let queue = DispatchQueue(label: "o2code.browser.forward.\(there)")
    let handler = Mutex<Listener?>(nil)
    let accept: @Sendable (NWConnection) -> Void = { connection in
      handler.withLock { $0 }?.carry(connection, to: there, over: tunnel, on: queue)
    }
    // Whatever answers on that number here keeps it: the page must not lose this Mac's own servers.
    var wanted = there
    for host in ["127.0.0.1", "::1"] where wanted != 0 { if await answers(there, on: host) { wanted = 0 } }
    var first: NWListener
    do {
      first = try await open(on: "127.0.0.1", port: wanted, queue: queue, accept)
    } catch where wanted != 0 {
      wanted = 0
      first = try await open(on: "127.0.0.1", port: 0, queue: queue, accept)
    }
    let port = Int(first.port?.rawValue ?? 0)
    // localhost resolves to ::1 first, so both are needed. Without it WebKit still tries 127.0.0.1.
    let second = try? await open(on: "::1", port: port, queue: queue, accept)
    let listener = Listener(port: port, listeners: [first] + (second.map { [$0] } ?? []))
    handler.withLock { $0 = listener }
    return listener
  }

  static func open(on host: String, port: Int, queue: DispatchQueue, _ accept: @escaping @Sendable (NWConnection) -> Void) async throws -> NWListener {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port))!)
    let listener = try NWListener(using: parameters)
    listener.newConnectionHandler = accept
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      let answered = Mutex(false)
      listener.stateUpdateHandler = { state in
        let result: Result<Void, Error>? = switch state {
        case .ready: .success(())
        case .failed(let error), .waiting(let error): .failure(error)
        case .cancelled: .failure(CancellationError())
        default: nil
        }
        guard let result, answered.withLock({ done in defer { done = true }; return !done }) else { return }
        if case .failure = result { listener.cancel() }
        continuation.resume(with: result)
      }
      listener.start(queue: queue)
    }
    return listener
  }

  @concurrent private static func answers(_ port: Int, on host: String) async -> Bool {
    let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port))!, using: .tcp)
    defer { connection.cancel() }
    return await withCheckedContinuation { continuation in
      let answered = Mutex(false)
      let finish: @Sendable (Bool) -> Void = { result in
        if answered.withLock({ done in defer { done = true }; return !done }) { continuation.resume(returning: result) }
      }
      connection.stateUpdateHandler = { state in
        switch state {
        case .ready: finish(true)
        case .failed, .waiting, .cancelled: finish(false)
        default: break
        }
      }
      connection.start(queue: .global())
      DispatchQueue.global().asyncAfter(deadline: .now() + 1) { finish(false) }
    }
  }

  private func carry(_ connection: NWConnection, to there: Int, over tunnel: Tunnel, on queue: DispatchQueue) {
    Task { @concurrent in
      // Other people on this Mac must not get to the other machine through here.
      guard case .hostPort(let host, let peer) = connection.endpoint, open.withLock({ $0.count }) < 64,
        await Self.isOwnedHere("\(host)".contains(":") ? "::1" : "127.0.0.1", peer: Int(peer.rawValue))
      else { return connection.cancel() }
      let socket = URLSession.shared.webSocketTask(with: tunnel.request(there))
      socket.maximumMessageSize = 16 << 20
      open.withLock { $0[ObjectIdentifier(connection)] = (connection, socket) }
      // Cancelling lets go of the handler, and with it of this.
      connection.stateUpdateHandler = { state in
        if case .failed = state { self.drop(connection) }
      }
      connection.start(queue: queue)
      socket.resume()
      send(connection, to: socket)
      receive(socket, to: connection)
    }
  }

  private func drop(_ connection: NWConnection) {
    let socket = open.withLock { $0.removeValue(forKey: ObjectIdentifier(connection))?.1 }
    socket?.cancel(with: .goingAway, reason: nil)
    connection.cancel()
  }

  private func send(_ connection: NWConnection, to socket: URLSessionWebSocketTask) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, isDone, error in
      let next: @Sendable () -> Void = {
        if isDone || error != nil { self.drop(connection) } else { self.send(connection, to: socket) }
      }
      guard let data, !data.isEmpty else { return next() }
      socket.send(.data(data)) { if $0 == nil { next() } else { self.drop(connection) } }
    }
  }

  private func receive(_ socket: URLSessionWebSocketTask, to connection: NWConnection) {
    socket.receive { result in
      guard case .success(let message) = result else {
        // What was sent goes out before the end does.
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in self.drop(connection) })
        return
      }
      let data = switch message {
      case .data(let data): data
      case .string(let text): Data(text.utf8)
      @unknown default: Data()
      }
      connection.send(content: data, completion: .contentProcessed { error in
        if error == nil { self.receive(socket, to: connection) } else { self.drop(connection) }
      })
    }
  }

  /// lsof run as this user lists only this user's sockets, so finding the other end says it is ours.
  @concurrent private static func isOwnedHere(_ host: String, peer: Int) async -> Bool {
    let address = host.contains(":") ? "[\(host)]" : host
    let process = Process()
    process.executableURL = URL(filePath: "/usr/sbin/lsof")
    process.arguments = ["-nP", "-a", "-u", String(getuid()), "-iTCP@\(address):\(peer)", "-F", "n"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return false }
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return output.split(separator: "\n").contains { $0.hasPrefix("n\(address):\(peer)->") }
  }
}
