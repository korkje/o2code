import Foundation
import Synchronization

public enum ConnectionError: LocalizedError {
  case closed(String)
  /// The server ran the request and refused it.
  case rejected(JSON)
  /// The socket works but the answer did not come. The server may still have done it.
  case unanswered

  public var errorDescription: String? {
    switch self {
    case .closed(let reason): "The connection to T3 closed: \(reason)"
    case .unanswered: "T3 didn’t confirm this in time. Check the thread before you try again."
    case .rejected(let cause): ConnectionError.message(in: cause) ?? "T3 rejected the request."
    }
  }

  /// Effect encodes a failure as a list of causes; the readable message sits at different depths.
  static func message(in cause: JSON) -> String? {
    // Git and other tools say what went wrong in `detail`, and only which call it was in `message`.
    for key in ["detail", "message"] { if let text = cause[key]?.string, !text.isEmpty { return text } }
    for key in ["error", "defect", "cause"] {
      if let inner = cause[key], let text = inner.string ?? message(in: inner) { return text }
    }
    for item in cause.array ?? [] { if let text = message(in: item) { return text } }
    return nil
  }
}

/// One WebSocket speaking Effect RPC as JSON: `Request` out, `Chunk` and `Exit` back.
///
/// The server sends the next chunk of a stream only after an `Ack`, so a slow reader slows the
/// server down instead of filling memory.
public final class Connection: Sendable {
  private enum Route {
    case call(CheckedContinuation<JSON, Error>)
    case stream(AsyncThrowingStream<[JSON], Error>.Continuation)

    func finish(_ result: Result<JSON, Error>) {
      switch (self, result) {
      case (.call(let continuation), _): continuation.resume(with: result)
      case (.stream(let continuation), .success): continuation.finish()
      case (.stream(let continuation), .failure(let error)): continuation.finish(throwing: error)
      }
    }
  }

  private struct State {
    var routes: [String: Route] = [:]
    var lastId = 0
    var lastFrame = ContinuousClock.now
    var closed: String?
    var heartbeat: Task<Void, Never>?
  }

  public let session: Session
  private let socket: URLSessionWebSocketTask
  private let state = Mutex(State())

  public init(session: Session) {
    self.session = session
    var request = URLRequest(url: session.server.socket)
    request.setValue("Bearer \(session.token)", forHTTPHeaderField: "Authorization")
    socket = URLSession.shared.webSocketTask(with: request)
    socket.maximumMessageSize = 256 << 20
  }

  deinit { close(reason: "released") }

  public func open() {
    socket.resume()
    receive()
    let heartbeat = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(5))
        guard let self, !Task.isCancelled else { return }
        if self.state.withLock({ ContinuousClock.now - $0.lastFrame }) > .seconds(15) {
          return self.close(reason: "no answer for 15 seconds")
        }
        self.send(["_tag": "Ping"])
      }
    }
    state.withLock { $0.heartbeat = heartbeat }
  }

  public func close(reason: String = "closed") {
    let (routes, heartbeat) = state.withLock { state in
      if state.closed == nil { state.closed = reason }
      defer { state.routes = [:]; state.heartbeat = nil }
      return (Array(state.routes.values), state.heartbeat)
    }
    heartbeat?.cancel()
    socket.cancel(with: .normalClosure, reason: nil)
    for route in routes { route.finish(.failure(ConnectionError.closed(reason))) }
  }

  // MARK: Requests

  public func call(_ method: String, _ payload: JSON = [:]) async throws -> JSON {
    if Self.isBlocked(method) { throw ConnectionError.rejected(["message": .string("\(method) is blocked in tests")]) }
    let id = newId()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        begin(id, .call(continuation), method, payload)
      }
    } onCancel: {
      drop(id)
    }
  }

  /// As `call`, but gives up waiting after `limit`.
  public func call(_ method: String, _ payload: JSON, limit: Duration) async throws -> JSON {
    try await withThrowingTaskGroup(of: JSON.self) { group in
      group.addTask { try await self.call(method, payload) }
      group.addTask {
        try await Task.sleep(for: limit)
        throw ConnectionError.unanswered
      }
      defer { group.cancelAll() }
      return try await group.next()!
    }
  }

  /// Calls `body` with each batch of values, and asks for the next batch once `body` returns. Runs where the caller runs.
  nonisolated(nonsending) public func stream(_ method: String, _ payload: JSON, _ body: ([JSON]) async throws -> Void) async throws {
    let id = newId()
    let batches = AsyncThrowingStream<[JSON], Error> { continuation in
      continuation.onTermination = { [weak self] reason in
        if case .cancelled = reason { self?.drop(id) }
      }
      begin(id, .stream(continuation), method, payload)
    }
    for try await batch in batches {
      try await body(batch)
      send(["_tag": "Ack", "requestId": .string(id)])
    }
    try Task.checkCancellation()
  }

  private func newId() -> String {
    state.withLock { $0.lastId += 1; return String($0.lastId) }
  }

  /// Registers and sends in one step under the lock. A cancellation then either comes before it,
  /// and nothing is sent, or finds the route and sends its interrupt after the request.
  private func begin(_ id: String, _ route: Route, _ method: String, _ payload: JSON) {
    let request: JSON = ["_tag": "Request", "id": .string(id), "tag": .string(method), "payload": payload, "headers": []]
    let refusal: Error? = state.withLock { state in
      if let closed = state.closed { return ConnectionError.closed(closed) }
      if Task.isCancelled { return CancellationError() }
      state.routes[id] = route
      send(request)
      return nil
    }
    if let refusal { route.finish(.failure(refusal)) }
  }

  private func drop(_ id: String) {
    let route = state.withLock { state in
      let route = state.routes.removeValue(forKey: id)
      if route != nil { send(["_tag": "Interrupt", "requestId": .string(id), "interruptors": []]) }
      return route
    }
    route?.finish(.failure(CancellationError()))
  }

  // MARK: Frames

  private func send(_ message: JSON) {
    socket.send(.string(message.serialized())) { [weak self] error in
      if let error { self?.close(reason: error.localizedDescription) }
    }
  }

  private func receive() {
    socket.receive { [weak self] result in
      guard let self else { return }
      switch result {
      case .failure(let error): self.close(reason: error.localizedDescription)
      case .success(let message):
        self.state.withLock { $0.lastFrame = .now }
        let data = switch message {
        case .string(let text): Data(text.utf8)
        case .data(let bytes): bytes
        @unknown default: Data()
        }
        if let frame = try? JSON.parse(data) { for item in frame.array ?? [frame] { self.handle(item) } }
        self.receive()
      }
    }
  }

  private func handle(_ frame: JSON) {
    let id = frame["requestId"]?.string ?? frame["requestId"]?.int.map(String.init) ?? ""
    switch frame["_tag"]?.string {
    case "Chunk":
      if case .stream(let continuation) = state.withLock({ $0.routes[id] }) { continuation.yield(frame["values"]?.array ?? []) }
    case "Exit":
      guard let route = state.withLock({ $0.routes.removeValue(forKey: id) }) else { return }
      let exit = frame["exit"] ?? .null
      route.finish(
        exit["_tag"]?.string == "Success"
          ? .success(exit["value"] ?? .null) : .failure(ConnectionError.rejected(exit["cause"] ?? exit)))
    case "Defect": close(reason: "server fault")
    default: break
    }
  }
}

extension Connection {
  /// `O2_BLOCK` names calls this process must never make, such as `pullRequests.comment` or
  /// `issues.*`. dev/feature.sh sets it, so a test can't act on someone's real account.
  private static let blocked = (ProcessInfo.processInfo.environment["O2_BLOCK"] ?? "").split(separator: ",").map(String.init)

  static func isBlocked(_ method: String) -> Bool {
    blocked.contains { $0.hasSuffix("*") ? method.hasPrefix($0.dropLast()) : method == $0 }
  }
}
