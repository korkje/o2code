import Foundation
import T3Kit

/// A request the person or the server said no to, in words the app gets.
nonisolated struct Refusal: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

/// The host's side of the MCP Apps protocol, a port of T3's client-runtime/src/mcpApps/host.ts.
/// It only reads and answers messages; what they ask for is done by `Actions`.
final class McpHost {
  struct Actions {
    var post: (JSON) -> Void
    var context: () -> [String: JSON]
    var callTool: (_ name: String, _ arguments: JSON) async throws -> JSON = { _, _ in throw Refusal("Request failed.") }
    var readResource: (_ uri: String) async throws -> JSON = { _ in throw Refusal("Request failed.") }
    /// `active` says the person had just clicked or typed in the app.
    var openLink: (_ url: String, _ active: Bool) async throws -> Void = { _, _ in throw Refusal("Request failed.") }
    var sendMessage: (_ text: String) async throws -> Void = { _ in throw Refusal("Request failed.") }
    var updateModelContext: (_ content: JSON?, _ structured: JSON?) async throws -> Void = { _, _ in throw Refusal("Request failed.") }
    var requestDisplayMode: (_ mode: String, _ active: Bool) async -> String = { _, _ in "inline" }
    var downloadFile: (_ files: [App.Download]) async throws -> Void = { _ in throw Refusal("Request failed.") }
    var teardownRequested: () -> Void = {}
    var sizeChanged: (_ width: Double?, _ height: Double?) -> Void = { _, _ in }
  }

  private static let maxBytes = 256 * 1024
  private static let maxPending = 16

  private let app: App.Reference
  private let version: String
  private let actions: Actions
  private var initialized = false
  private var disposed = false
  private var toolCall: (arguments: JSON, result: JSON?)?
  private var toolCallSent = false
  private var pending = 0
  private var sentContext: [String: JSON]?
  private var appDisplayModes: [String]?
  private var nextRequest = 0
  private var waiting: [String: () -> Void] = [:]

  init(app: App.Reference, version: String, actions: Actions) {
    self.app = app
    self.version = version
    self.actions = actions
  }

  private func post(_ message: [String: JSON]) {
    if !disposed { actions.post(.object(message.merging(["jsonrpc": "2.0"]) { $1 })) }
  }

  private func notify(_ method: String, _ params: JSON) { post(["method": .string(method), "params": params]) }
  private func respond(_ id: JSON, _ result: JSON) { post(["id": id, "result": result]) }
  private func fail(_ id: JSON, _ code: Int, _ message: String) {
    post(["id": id, "error": ["code": .number(Double(code)), "message": .string(message)]])
  }

  private func sendToolCall() {
    guard initialized, let toolCall, !toolCallSent else { return }
    toolCallSent = true
    notify("ui/notifications/tool-input", ["arguments": toolCall.arguments.object != nil ? toolCall.arguments : [:]])
    if let result = toolCall.result { notify("ui/notifications/tool-result", App.normalize(result)) }
  }

  func setToolCall(arguments: JSON, result: JSON?) {
    // A running call has no result yet; only its completion may replace it.
    if toolCall == nil || !toolCallSent {
      if toolCall?.result == nil { toolCall = (arguments, result) }
      return sendToolCall()
    }
    guard let old = toolCall, old.result == nil, let result else { return }
    toolCall = (old.arguments, result)
    notify("ui/notifications/tool-result", App.normalize(result))
  }

  func updateContext() {
    // Nothing may be sent before the app has finished initializing.
    guard initialized, let sent = sentContext else { return }
    let next = actions.context()
    let changes = next.filter { sent[$0.key] != $0.value }
    sentContext = next
    if !changes.isEmpty { notify("ui/notifications/host-context-changed", .object(changes)) }
  }

  /// Asks the app to wrap up before its page goes away, and waits for the answer or two seconds.
  func teardown() async {
    if disposed || !initialized { return disposed = true }
    let id = "o2-host-\(nextRequest)"
    nextRequest += 1
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let finish = { [weak self] in
        guard self?.waiting.removeValue(forKey: id) != nil else { return }
        continuation.resume()
      }
      waiting[id] = finish
      post(["id": .string(id), "method": "ui/resource-teardown", "params": [:]])
      Task {
        try? await Task.sleep(for: .seconds(2))
        finish()
      }
    }
    disposed = true
  }

  func dispose() {
    disposed = true
    for finish in Array(waiting.values) { finish() }
  }

  /// One message the app posted; where it came from was checked already.
  func receive(_ data: JSON, active: Bool = false) {
    guard !disposed, data.object != nil, data["jsonrpc"]?.string == "2.0" else { return }
    let id = data["id"].flatMap { $0.string != nil || $0.number?.isFinite == true ? $0 : nil }
    let method = data["method"]?.string
    if data.serialized().utf8.count > Self.maxBytes {
      if let id, method != nil { fail(id, -32600, "Message too large.") }
      return
    }
    guard let method else {
      if let id = id?.string, data["result"] != nil || data["error"] != nil { waiting[id]?() }
      return
    }
    let params = data["params"].flatMap { $0.object != nil ? $0 : nil } ?? [:]
    if let id { handle(id, method, params, active: active) } else { handle(method, params) }
  }

  private func answer(_ id: JSON, _ run: @escaping () async throws -> JSON) {
    guard pending < Self.maxPending else { return fail(id, -32000, "Too many requests in flight.") }
    pending += 1
    Task {
      do {
        let result = try await run()
        pending -= 1
        respond(id, result)
      } catch {
        pending -= 1
        let message = error.localizedDescription.trimmingCharacters(in: .whitespaces)
        fail(id, -32000, message.isEmpty ? "Request failed." : message)
      }
    }
  }

  private func handle(_ id: JSON, _ method: String, _ params: JSON, active: Bool) {
    switch method {
    case "ui/initialize":
      appDisplayModes = params["appCapabilities"]?["availableDisplayModes"]?.array?.compactMap(\.string)
      let context = actions.context()
      sentContext = context
      var sandbox: [String: JSON] = [:]
      if !app.csp.isEmpty { sandbox["csp"] = .object(app.csp.mapValues { .array($0.map(JSON.string)) }) }
      if !app.permissions.isEmpty { sandbox["permissions"] = .object(Dictionary(uniqueKeysWithValues: app.permissions.map { ($0, JSON.object([:])) })) }
      respond(id, [
        "protocolVersion": .string(App.protocolVersion),
        "hostInfo": ["name": "o2-code", "version": .string(version)],
        "hostCapabilities": [
          "openLinks": [:], "serverTools": [:], "serverResources": [:], "logging": [:], "message": ["text": [:]],
          "updateModelContext": ["text": [:], "structuredContent": [:]], "downloadFile": [:], "sandbox": .object(sandbox),
        ],
        "hostContext": .object(context),
      ])
    case "ping":
      respond(id, [:])
    case "tools/call":
      let arguments = params["arguments"].flatMap { $0.isNull ? nil : $0 } ?? [:]
      guard let name = params["name"]?.string, !name.trimmingCharacters(in: .whitespaces).isEmpty, arguments.object != nil else {
        return fail(id, -32602, "tools/call needs a tool name and object arguments.")
      }
      answer(id) { [actions] in App.normalize(try await actions.callTool(name, arguments)) }
    case "resources/read":
      guard let uri = params["uri"]?.string, !uri.trimmingCharacters(in: .whitespaces).isEmpty else { return fail(id, -32602, "resources/read needs a uri.") }
      answer(id) { [actions] in try await actions.readResource(uri) }
    case "ui/open-link":
      guard let url = params["url"]?.string, url.prefixMatch(of: /(?i)https?:\/\//) != nil else { return fail(id, -32602, "Only http(s) links can be opened.") }
      answer(id) { [actions] in
        try await actions.openLink(url, active)
        return [:]
      }
    case "ui/message":
      // The library sends a list of blocks; the specification shows one.
      let blocks = params["content"]?.array ?? [params["content"] ?? .null]
      let texts = blocks.compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }
      guard params["role"]?.string == "user", !blocks.isEmpty, texts.count == blocks.count else {
        return fail(id, -32602, "Only text messages from the user role are supported.")
      }
      let text = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return fail(id, -32602, "ui/message needs non-empty text.") }
      answer(id) { [actions] in
        try await actions.sendMessage(text)
        return [:]
      }
    case "ui/request-display-mode":
      let current = actions.context()["displayMode"]?.string ?? "inline"
      let available = actions.context()["availableDisplayModes"]?.array?.compactMap(\.string) ?? []
      // A mode the host lacks, or the app did not declare, leaves the current one.
      guard let mode = params["mode"]?.string, mode != current, available.contains(mode), appDisplayModes?.contains(mode) != false else {
        return respond(id, ["mode": .string(current)])
      }
      answer(id) { [actions] in ["mode": .string(await actions.requestDisplayMode(mode, active))] }
    case "ui/update-model-context":
      let (content, structured) = (params["content"], params["structuredContent"])
      guard content == nil || content?.array != nil, structured == nil || structured?.object != nil else {
        return fail(id, -32602, "Model context needs content blocks or an object of structured content.")
      }
      answer(id) { [actions] in
        try await actions.updateModelContext(content, structured)
        return [:]
      }
    case "ui/download-file":
      guard let files = App.downloads(params["contents"]) else { return fail(id, -32602, "ui/download-file needs embedded resources or resource links.") }
      answer(id) { [actions] in
        do {
          try await actions.downloadFile(files)
          return [:]
        } catch is Refusal {
          return ["isError": true]
        }
      }
    default:
      fail(id, -32601, "Method not found: \(method)")
    }
  }

  private func handle(_ method: String, _ params: JSON) {
    switch method {
    case "ui/notifications/initialized":
      guard !initialized else { return }
      initialized = true
      sendToolCall()
      updateContext()
    case "ui/notifications/size-changed":
      let (width, height) = (params["width"]?.number, params["height"]?.number)
      if width != nil || height != nil { actions.sizeChanged(width, height) }
    case "ui/notifications/request-teardown":
      actions.teardownRequested()
    default:
      break
    }
  }
}
