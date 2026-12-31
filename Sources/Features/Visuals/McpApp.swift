import AppKit
import O2Core
import SwiftUI
import T3Kit

/// One MCP app in a thread: its page, the host that talks to it, and what it asks the person.
@Observable final class McpApp {
  enum State: Equatable {
    case waiting, running, closed, left, outdated
    case failed(String)
  }

  let reference: App.Reference
  let thread: ThreadModel
  let itemId: String
  /// The thread the app was made in, which a fork is not.
  let source: String
  @ObservationIgnored weak var item: InlineItem?
  private(set) var state = State.waiting
  private(set) var page: Page?
  private(set) var isExpanded = false
  @ObservationIgnored private var host: McpHost?
  @ObservationIgnored private var height = App.defaultHeight
  @ObservationIgnored private var width = 720.0
  @ObservationIgnored private var isDark = false
  @ObservationIgnored private var isLoading = false
  @ObservationIgnored private var tool: JSON?
  /// The questions on screen, so they go when the app does.
  @ObservationIgnored private(set) var asking: [NSAlert] = []

  init(_ reference: App.Reference, itemId: String, source: String?, in thread: ThreadModel) {
    self.source = source ?? thread.id.id
    self.reference = reference
    self.itemId = itemId
    self.thread = thread
  }

  private var target: [String: JSON] { ["threadId": .string(source), "itemId": .string(itemId)] }

  // MARK: Loading

  func load(isDark: Bool) async {
    self.isDark = isDark
    guard state == .waiting, !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      // A new document each time: the server binds it to the proof it hands out.
      let (url, reply) = try await Visuals.asset(
        [
          "_tag": "attachment", "attachmentId": .string(reference.attachmentId), "fileName": .string(reference.fileName), "mimeType": "text/html",
          "disposition": "inline", "renderIntent": "mcp-app", "mcpAppDocumentId": .string(UUID().uuidString.lowercased()),
        ], for: thread)
      // Only a server that binds the app to its document gets a bridge; without one it can't run.
      guard let proof = reply["mcpAppDocumentProof"]?.string else { return state = .outdated }
      start(url.appending(queryItems: [URLQueryItem(name: "t3-color-scheme", value: isDark ? "dark" : "light")]), proof: proof)
    } catch {
      state = .failed(error.localizedDescription)
    }
  }

  private func start(_ url: URL, proof: String) {
    let page = Page(url: url, frame: .app(allow: reference.allow, proof: proof), title: "\(reference.server) app", isDark: isDark)
    let host = McpHost(app: reference, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev", actions: actions())
    page.failed = { [weak self] in self?.stop(.failed($0)) }
    page.message = { [weak self, weak host] message, active, _ in
      switch message["t3"]?.string {
      case "navigated": self?.stop(.left)
      case "unlinked": self?.stop(.outdated)
      default: host?.receive(message, active: active)
      }
    }
    self.page = page
    self.host = host
    state = .running
    Task { await deliver(to: host) }
  }

  /// The call that made the app: its input and result, and what the tool is.
  private func deliver(to host: McpHost) async {
    guard let connection = Visuals.server(thread)?.connection else { return }
    async let entry = connection.call("orchestration.getTurnItem", .object(target), limit: .seconds(30))
    async let info = connection.call("mcpApps.toolInfo", .object(target.merging(["name": .string(reference.tool)]) { $1 }), limit: .seconds(30))
    if let item = try? await entry["item"], self.host === host {
      host.setToolCall(arguments: item["input"] ?? [:], result: item["output"]?["result"])
    }
    tool = try? await info["tool"]
    if self.host === host { host.updateContext() }
  }

  private func stop(_ next: State) {
    host?.dispose()
    host = nil
    endQuestions()
    if isExpanded { Viewer.close() }
    page?.close()
    page = nil
    state = next
    // One that only went out of view keeps its room.
    if next != .closed, next != .waiting, let item { item.height = 60 }
  }

  /// The view went away with its thread.
  func end() {
    guard page != nil, !isExpanded else { return }
    let host = host
    Task {
      await host?.teardown()
      if self.host === host { stop(.waiting) }
    }
  }

  func again() {
    state = .waiting
    height = App.defaultHeight
    item?.height = height
    Task { await load(isDark: isDark) }
  }

  // MARK: What the app is told

  private func context() -> [String: JSON] {
    let theme = Theme.current(dark: isDark)
    let size = page?.web.frame.size ?? .zero
    var context: [String: JSON] = [
      "theme": .string(theme.appearance), "styles": ["variables": .object(App.styleVariables(theme.variables).mapValues(JSON.string))],
      "displayMode": .string(isExpanded ? "fullscreen" : "inline"), "availableDisplayModes": ["inline", "fullscreen"],
      "containerDimensions": isExpanded
        ? ["width": .number(size.width.rounded()), "height": .number(size.height.rounded())]
        : ["width": .number(width.rounded()), "maxHeight": .number(App.maxHeight)],
      "platform": "desktop", "locale": .string(Locale.current.identifier(.bcp47)), "timeZone": .string(TimeZone.current.identifier),
      "userAgent": "o2-code", "deviceCapabilities": ["touch": false, "hover": true],
      "safeAreaInsets": ["top": 0, "right": 0, "bottom": 0, "left": 0],
    ]
    if let tool, !tool.isNull { context["toolInfo"] = ["tool": tool] }
    return context
  }

  func fit(width: Double) {
    guard width > 0, width != self.width, !isExpanded else { return }
    self.width = width
    host?.updateContext()
  }

  func adopt(isDark: Bool) {
    guard self.isDark != isDark else { return }
    self.isDark = isDark
    page?.setDark(isDark)
    host?.updateContext()
  }

  // MARK: What the app asks for

  private func actions() -> McpHost.Actions {
    McpHost.Actions(
      post: { [weak self] in self?.page?.post($0) },
      context: { [weak self] in self?.context() ?? [:] },
      callTool: { [weak self] in try await Self.alive(self).callTool($0, $1) },
      readResource: { [weak self] in try await Self.alive(self).request("mcpApps.readResource", ["uri": .string($0)]) },
      openLink: { [weak self] url, active in
        _ = try Self.alive(self)
        guard active else { throw Refusal("Links open only from a click in the app.") }
        Visuals.open(url)
      },
      sendMessage: { [weak self] in try await Self.alive(self).send($0) },
      updateModelContext: { [weak self] in try await Self.alive(self).remember($0, $1) },
      requestDisplayMode: { [weak self] in self?.display($0, active: $1) ?? "inline" },
      downloadFile: { [weak self] in try await Self.alive(self).download($0) },
      teardownRequested: { [weak self] in self?.windDown() },
      sizeChanged: { [weak self] _, height in if let height { self?.grow(height) } })
  }

  private static func alive(_ app: McpApp?) throws -> McpApp {
    guard let app, app.page != nil else { throw Refusal("The app document was closed.") }
    return app
  }

  /// A request to the app's server, with what went wrong in T3's words.
  private func request(_ method: String, _ fields: [String: JSON]) async throws -> JSON {
    guard let connection = Visuals.server(thread)?.connection else { throw Refusal("Not connected to the server.") }
    do {
      return try await connection.call(method, .object(target.merging(fields) { $1 }), limit: .seconds(120))
    } catch ConnectionError.rejected(let cause) {
      throw Refusal(Self.reason(in: cause) ?? ConnectionError.rejected(cause).localizedDescription)
    }
  }

  /// T3's messages for `McpAppRequestError`, which sends only the reason.
  nonisolated static func reason(in cause: JSON) -> String? {
    if let reason = cause["reason"]?.string {
      return [
        "not-an-app": "This tool call has no MCP app.", "provider-unsupported": "This thread's provider cannot run MCP app requests.",
        "session-stopped": "The app's thread is not running. Send a message in the thread that created it to use the app again.",
        "tool-not-callable": "This app cannot call that tool.", "unsupported-content": "Only text and structured content are supported.",
        "request-failed": "The app's MCP server request failed.",
      ][reason]
    }
    let inner = (cause.array ?? []) + ["error", "cause", "defect"].compactMap { cause[$0] }
    return inner.lazy.compactMap { reason(in: $0) }.first
  }

  private func callTool(_ name: String, _ arguments: JSON) async throws -> JSON {
    let host = host
    let info = try await request("mcpApps.toolInfo", ["name": .string(name)])
    guard self.host === host else { throw Refusal("The app document was closed.") }
    guard info["callable"]?.bool == true else { throw Refusal("This app cannot call that tool.") }
    // Anything that may change something is asked about first.
    if info["readOnly"]?.bool != true {
      try await ask(
        "Allow \(reference.server) to run \(info["title"]?.string ?? name)?", showing: Self.pretty(arguments), yes: "Allow", for: host)
    }
    return try await request("mcpApps.callTool", ["name": .string(name), "arguments": arguments])
  }

  private func send(_ text: String) async throws {
    try await ask("Send this message from \(reference.server)?", showing: text, yes: "Send", for: host)
    guard let app = Visuals.app, let server = Visuals.server(thread),
      await app.perform(.send(threadId: thread.id.id, text: text, delivery: .auto), on: server)
    else { throw Refusal("The message could not be sent.") }
  }

  private func remember(_ content: JSON?, _ structured: JSON?) async throws {
    var fields: [String: JSON] = ["conversationThreadId": .string(thread.id.id)]
    fields["content"] = content
    fields["structuredContent"] = structured
    _ = try await request("mcpApps.updateModelContext", fields)
  }

  private func download(_ files: [App.Download]) async throws {
    let host = host
    let names = files.map(\.name).joined(separator: ", ")
    try await ask("Save \(names) from \(reference.server)?", showing: nil, yes: "Save", for: host)
    for file in files {
      var data = file.data
      if let uri = file.uri { data = App.bytes(try await request("mcpApps.readResource", ["uri": .string(uri)])["contents"]?.array?.first) }
      guard self.host === host else { throw Refusal("The app document was closed.") }
      guard let data else { throw Refusal("\(file.name) has no contents.") }
      guard data.count <= App.maxDownload else { throw Refusal("\(file.name) is too large to save.") }
      try Saving.download(data, as: file.name)
    }
  }

  private static func pretty(_ json: JSON) -> String {
    guard let value = try? JSONSerialization.jsonObject(with: Data(json.serialized().utf8), options: .fragmentsAllowed),
      let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    else { return json.serialized() }
    return String(decoding: data, as: UTF8.self)
  }

  /// A sheet over the window the app is in. Return does not agree, since it can appear mid-typing.
  private func ask(_ question: String, showing detail: String?, yes: String, for asker: McpHost?) async throws {
    guard asker != nil, asker === host, let window = page?.web.window else { throw Refusal("O2 Code could not ask for approval here.") }
    let alert = NSAlert()
    alert.messageText = question
    if let detail { alert.accessoryView = Self.box(detail) }
    let agree = alert.addButton(withTitle: yes)
    agree.keyEquivalent = ""
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    asking.append(alert)
    let response = await alert.beginSheetModal(for: window)
    asking.removeAll { $0 === alert }
    guard response == .alertFirstButtonReturn else { throw Refusal("Declined by the user.") }
    guard asker === host else { throw Refusal("The app document was closed.") }
  }

  /// All of it, scrolling when long, so nothing agreed to is out of sight.
  private static func box(_ text: String) -> NSView {
    let scroll = NSTextView.scrollableTextView()
    scroll.frame = NSRect(x: 0, y: 0, width: 360, height: min(180, 22 + 15 * Double(text.split(separator: "\n").count)))
    let view = scroll.documentView as? NSTextView
    view?.string = text
    view?.isEditable = false
    view?.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    scroll.borderType = .bezelBorder
    return scroll
  }

  private func endQuestions() {
    for alert in asking { (alert.window.sheetParent ?? page?.web.window)?.endSheet(alert.window, returnCode: .alertSecondButtonReturn) }
  }

  // MARK: Size and window

  private func grow(_ reported: Double) {
    // The window's height says nothing about the room in the thread.
    guard !isExpanded else { return }
    height = App.clampHeight(reported)
    item?.height = height
  }

  private func display(_ mode: String, active: Bool) -> String {
    if mode == "fullscreen" {
      guard active, thread.pending.isEmpty, asking.isEmpty else { return isExpanded ? "fullscreen" : "inline" }
      expand()
    } else if isExpanded {
      Viewer.close()
    }
    return mode
  }

  func expand() {
    guard let page, !isExpanded else { return }
    isExpanded = true
    Viewer.show(reference.server, AppViewer(app: self, page: page)) { [weak self] in
      self?.isExpanded = false
      self?.host?.updateContext()
    }
    Task { host?.updateContext() }
  }

  private func windDown() {
    if isExpanded { return Viewer.close() }
    let host = host
    Task {
      await host?.teardown()
      if self.host === host { stop(.closed) }
    }
  }
}

private struct AppViewer: View {
  let app: McpApp
  let page: Page
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    WebHolder(web: page.web)
      .onChange(of: scheme) { app.adopt(isDark: scheme == .dark) }
  }
}

struct McpAppView: View {
  let app: McpApp
  @Environment(\.colorScheme) private var scheme
  @State private var distance = Double.infinity

  private var server: String { app.reference.server }

  var body: some View {
    content
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onGeometryChange(for: CGFloat.self, of: \.size.width) { app.fit(width: $0) }
      .background(Near { distance = $0 })
      // Loaded once near, and kept, since a reload would lose what was done in it.
      .onChange(of: distance) { if distance <= 0.75 { Task { await app.load(isDark: scheme == .dark) } } }
      // The view can come back while the one before it is still being put away.
      .onChange(of: app.state) { if app.state == .waiting, distance <= 0.75 { Task { await app.load(isDark: scheme == .dark) } } }
      .onChange(of: scheme) { app.adopt(isDark: scheme == .dark) }
      // What the agent needs from the person comes before a full window.
      .onChange(of: app.thread.pending.isEmpty) { if app.isExpanded, !app.thread.pending.isEmpty { Viewer.close() } }
      .onDisappear { app.end() }
  }

  @ViewBuilder private var content: some View {
    switch app.state {
    case .waiting:
      ProgressView().controlSize(.small).accessibilityLabel("Loading the \(server) app")
    case .running:
      if let page = app.page {
        if app.isExpanded {
          note("The \(server) app is open in its own window.", button: "Show Here") { Viewer.close() }
        } else {
          WebHolder(web: page.web)
            .overlay { if app.reference.prefersBorder == true { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator).allowsHitTesting(false) } }
            .contextMenu { Button("Open Larger") { app.expand() } }
            .accessibilityAction(named: "Open Larger") { app.expand() }
        }
      }
    case .closed: note("The \(server) app was closed.", button: "Show App", action: app.again)
    case .left: note("The \(server) app left its page and was stopped.", button: "Start Again", action: app.again)
    case .outdated: note("The \(server) app needs a newer T3 Code server on this environment. Update the server to use it.", button: nil) {}
    case .failed(let reason): note("Couldn’t load the \(server) app. \(reason)", button: "Try Again", action: app.again)
    }
  }

  private func note(_ text: String, button: String?, action: @escaping () -> Void) -> some View {
    VStack(spacing: 6) {
      Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
      if let button { Button(button, action: action).controlSize(.small) }
    }
  }
}
