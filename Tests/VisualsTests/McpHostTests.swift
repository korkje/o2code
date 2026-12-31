import Foundation
import T3Kit
import Testing

@testable import Visuals

/// T3's cases from client-runtime/src/mcpApps/host.test.ts.
@Suite struct McpHostTests {
  final class Record {
    var sent: [JSON] = []
    var theme = "dark"
    var mode = "inline"
    var messages: [String] = []
    var calls: [JSON] = []
    var contexts: [[JSON?]] = []
    var downloads: [[App.Download]] = []

    func reply(_ id: JSON) -> JSON? { sent.first { $0["id"] == id } }
    func told(_ method: String) -> [JSON] { sent.filter { $0["method"]?.string == method }.compactMap { $0["params"] } }
  }

  func make(_ record: Record, _ change: (inout McpHost.Actions) -> Void = { _ in }) throws -> McpHost {
    let app = try #require(App.Reference([
      "attachmentId": "thread-1-app", "server": "weather", "tool": "get_weather", "resourceUri": "ui://weather/dashboard",
      "csp": ["connectDomains": ["https://api.weather.test"]],
    ]))
    var actions = McpHost.Actions(
      post: { record.sent.append($0) },
      context: {
        ["theme": .string(record.theme), "displayMode": .string(record.mode), "availableDisplayModes": ["inline", "fullscreen"], "platform": "desktop"]
      })
    actions.callTool = { name, _ in ["content": [["type": "text", "text": .string("called \(name)")]]] }
    actions.sendMessage = { record.messages.append($0) }
    actions.updateModelContext = { record.contexts.append([$0, $1]) }
    actions.downloadFile = { record.downloads.append($0) }
    actions.requestDisplayMode = { mode, _ in
      record.mode = mode
      return mode
    }
    change(&actions)
    return McpHost(app: app, version: "1.0.0", actions: actions)
  }

  func initialize(_ host: McpHost, _ capabilities: JSON = [:]) {
    host.receive(["jsonrpc": "2.0", "id": "init", "method": "ui/initialize", "params": ["appCapabilities": capabilities]])
    host.receive(["jsonrpc": "2.0", "method": "ui/notifications/initialized"])
  }

  func request(_ id: JSON, _ method: String, _ params: JSON = [:]) -> JSON {
    ["jsonrpc": "2.0", "id": id, "method": .string(method), "params": params]
  }

  /// Lets the answers that run in tasks of their own arrive.
  func flush() async { for _ in 0..<20 { await Task.yield() } }

  func text(_ value: String) -> JSON { ["content": [["type": "text", "text": .string(value)]]] }

  @Test func initializesThenReplaysTheCall() throws {
    let record = Record()
    let host = try make(record)
    host.setToolCall(arguments: ["city": "Oslo"], result: text("Sunny"))
    host.receive(request(1, "ui/initialize", ["protocolVersion": "2026-01-26"]))
    let result = record.reply(1)?["result"]
    #expect(result?["protocolVersion"] == "2026-01-26")
    #expect(result?["hostCapabilities"]?["serverTools"] == [:])
    #expect(result?["hostCapabilities"]?["sandbox"]?["csp"] == ["connectDomains": ["https://api.weather.test"]])
    #expect(result?["hostContext"]?["theme"] == "dark")
    #expect(record.sent.count == 1)
    host.receive(["jsonrpc": "2.0", "method": "ui/notifications/initialized", "params": [:]])
    #expect(record.sent.dropFirst().map { $0["method"]?.string } == ["ui/notifications/tool-input", "ui/notifications/tool-result"])
    #expect(record.told("ui/notifications/tool-input") == [["arguments": ["city": "Oslo"]]])
    #expect(record.told("ui/notifications/tool-result") == [text("Sunny")])
  }

  @Test func dropsNullFieldsTheLibraryRefuses() async throws {
    let record = Record()
    let host = try make(record) { $0.callTool = { _, _ in ["content": [], "structuredContent": .null, "_meta": .null] } }
    initialize(host)
    host.setToolCall(arguments: [:], result: text("t").adding(["structuredContent": ["time": "t"], "_meta": .null]))
    host.receive(request(2, "tools/call", ["name": "get-time"]))
    await flush()
    #expect(record.told("ui/notifications/tool-result") == [text("t").adding(["structuredContent": ["time": "t"]])])
    #expect(record.reply(2)?["result"] == ["content": []])
  }

  @Test func sendsALaterResultWithoutRepeatingTheInput() throws {
    let record = Record()
    let host = try make(record)
    initialize(host)
    record.sent = []
    host.setToolCall(arguments: ["city": "Oslo"], result: nil)
    host.setToolCall(arguments: ["city": "Oslo"], result: text("Sunny"))
    host.setToolCall(arguments: ["city": "Bergen"], result: text("Rain"))
    #expect(record.sent.map { $0["method"]?.string } == ["ui/notifications/tool-input", "ui/notifications/tool-result"])
    #expect(record.told("ui/notifications/tool-result") == [text("Sunny")])
  }

  @Test func takesAMessageAsOneBlockOrAList() async throws {
    let record = Record()
    let host = try make(record)
    host.receive(request(1, "ui/message", ["role": "user", "content": ["type": "text", "text": "one"]]))
    host.receive(request(2, "ui/message", ["role": "user", "content": [["type": "text", "text": "two"]]]))
    host.receive(request(3, "ui/message", ["role": "user", "content": [["type": "image", "data": "x"]]]))
    host.receive(request(4, "ui/message", ["role": "user", "content": ["type": "text", "text": "   "]]))
    await flush()
    #expect(record.messages == ["one", "two"])
    #expect(record.reply(3)?["error"]?["code"] == -32602)
    #expect(record.reply(4)?["error"]?["code"] == -32602)
  }

  @Test func passesToolCallsOnAndReportsARefusal() async throws {
    let record = Record()
    let host = try make(record) {
      $0.callTool = { name, arguments in
        if name == "delete_everything" { throw Refusal("Declined by the user.") }
        record.calls.append(arguments)
        return ["content": [], "structuredContent": ["ok": true]]
      }
    }
    host.receive(request(7, "tools/call", ["name": "refresh"]))
    host.receive(request(8, "tools/call", ["name": "delete_everything", "arguments": [:]]))
    await flush()
    #expect(record.calls == [[:]])
    #expect(record.reply(7)?["result"] == ["content": [], "structuredContent": ["ok": true]])
    #expect(record.reply(8)?["error"] == ["code": -32000, "message": "Declined by the user."])
  }

  @Test func rejectsWhatItDoesNotKnow() throws {
    let record = Record()
    let host = try make(record)
    host.receive(request(1, "ui/open-link", ["url": "javascript:x"]))
    host.receive(request(3, "sampling/createMessage"))
    host.receive(request(4, "ui/message", ["role": "assistant"]))
    host.receive(request(5, "tools/call", ["name": "poll", "arguments": "all"]))
    host.receive(request(6, "ui/message", ["role": "user", "content": ["type": "text", "text": .string(String(repeating: "a", count: 300_000))]]))
    #expect(record.sent.map { $0["error"]?["code"]?.number } == [-32602, -32601, -32602, -32602, -32600])
  }

  @Test func switchesOnlyToADisplayModeBothSidesOffer() async throws {
    let record = Record()
    let host = try make(record)
    initialize(host, ["availableDisplayModes": ["inline", "fullscreen"]])
    host.receive(request(1, "ui/request-display-mode", ["mode": "pip"]))
    host.receive(request(2, "ui/request-display-mode", ["mode": "fullscreen"]))
    await flush()
    host.updateContext()
    #expect(record.reply(1)?["result"] == ["mode": "inline"])
    #expect(record.reply(2)?["result"] == ["mode": "fullscreen"])
    #expect(record.told("ui/notifications/host-context-changed") == [["displayMode": "fullscreen"]])

    let other = Record()
    let declined = try make(other)
    initialize(declined, ["availableDisplayModes": ["inline"]])
    declined.receive(request(3, "ui/request-display-mode", ["mode": "fullscreen"]))
    await flush()
    #expect(other.reply(3)?["result"] == ["mode": "inline"])
  }

  @Test func forwardsModelContextAndDownloads() async throws {
    let record = Record()
    let host = try make(record) {
      $0.downloadFile = { files in
        record.downloads.append(files)
        if files.count > 1 { throw Refusal("Declined by the user.") }
      }
    }
    initialize(host)
    let capabilities = record.reply("init")?["result"]?["hostCapabilities"]
    #expect(capabilities?["updateModelContext"] == ["text": [:], "structuredContent": [:]])
    #expect(capabilities?["downloadFile"] == [:])
    let content: JSON = [["type": "text", "text": "2 overdue"]]
    host.receive(request(1, "ui/update-model-context", ["content": content, "structuredContent": ["overdue": 2]]))
    let embedded: JSON = ["type": "resource", "resource": ["uri": "file:///report.csv", "mimeType": "text/csv", "text": "a,b"]]
    let link: JSON = ["type": "resource_link", "uri": "ui://todos/export", "name": "all.csv"]
    host.receive(request(2, "ui/download-file", ["contents": [embedded]]))
    host.receive(request(3, "ui/download-file", ["contents": [embedded, link]]))
    host.receive(request(4, "ui/download-file", ["contents": [[:]]]))
    await flush()
    #expect(record.contexts == [[content, ["overdue": 2]]])
    #expect(record.downloads.first == [App.Download(name: "report.csv", mimeType: "text/csv", data: Data("a,b".utf8))])
    #expect(record.reply(2)?["result"] == [:])
    #expect(record.reply(3)?["result"] == ["isError": true])
    #expect(record.reply(4)?["error"]?["code"] == -32602)
  }
}
