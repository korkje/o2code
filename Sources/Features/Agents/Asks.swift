import O2Core
import SwiftUI
import T3Kit

/// A tool server the agent could not use without a sign-in. The notice stays in the conversation; this is
/// where it is dealt with, for as long as it is news.
struct SignInBanners: View {
  let server: Server
  let thread: ThreadModel

  private struct Need: Identifiable {
    var entry: Entry
    var name: String
    var agentThread: String
    var id: String { entry.id }
  }

  private var needs: [Need] {
    let last = thread.detail.runs.values.filter { !$0.isQueued }.max { $0.ordinal < $1.ordinal }?.id
    let dismissed = server.settings["dismissedMcpSignIns"]?.array ?? []
    var found: [String: Need] = [:]
    for entry in thread.detail.entries where entry.isLocal && (entry.runId == nil || entry.runId == last) {
      guard let need = entry.signIn, !Mcp.isAgentServerOff(server.settings, need.server), !dismissed.contains(.string(need.server)) else { continue }
      found[need.server] = Need(entry: entry, name: need.server, agentThread: need.threadId)
    }
    return found.values.filter { !Dismissed.shared.keys.contains($0.id) }.sorted { $0.name < $1.name }
  }

  var body: some View {
    ForEach(needs) { need in SignInBanner(server: server, threadId: thread.id.id, name: need.name, agentThread: need.agentThread) { Dismissed.shared.keys.insert(need.id) } }
  }
}

private struct SignInBanner: View {
  let server: Server
  let threadId: String
  let name: String
  let agentThread: String
  let done: () -> Void
  @State private var page: URL?
  @State private var address = ""
  @State private var problem: String?
  @State private var isBusy = false
  @Environment(\.openURL) private var openURL

  var body: some View {
    Banner(symbol: "person.badge.key.fill", title: "\(name) needs a sign-in", message: page == nil ? "The agent goes on without its tools until then." : nil, dismiss: done) {
      if let page {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Button("Open the Page Again") { openURL(page) }
            Button("Copy Link") { copyText(page.absoluteString) }
            Button("Done", action: done)
          }
          HStack {
            SecureField("Address after approving", text: $address, prompt: Text("If the last page does not load, paste its address here")).labelsHidden().textFieldStyle(.roundedBorder).onSubmit(complete)
            Button("Continue", action: complete).disabled(address.allSatisfy(\.isWhitespace) || isBusy)
          }
          if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
        }
      } else {
        Button("Sign In…", action: start).disabled(isBusy)
        if !Mcp.isT3Server(server.settings, name), !name.contains(".") {
          Button("Turn Off") { Task { await Store.shared.update(server) { _ in .init(patch: ["setAgentMcpServerOff": ["name": .string(name), "off": true]]) } } }
            .help("Agents in T3 Code stop loading \(name). Its own settings stay as they are.")
        } else {
          Button("Don’t Ask Again") {
            Task { await Store.shared.update(server) { settings in .init(patch: ["dismissedMcpSignIns": .array((settings["dismissedMcpSignIns"]?.array ?? []) + [.string(name)])]) } }
          }
        }
        if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
      }
    }
  }

  private var target: [String: JSON] { ["threadId": .string(threadId), "providerThreadId": .string(agentThread), "server": .string(name)] }

  private func start() {
    isBusy = true
    problem = nil
    Task {
      defer { isBusy = false }
      guard let answer = await Store.shared.call(server, "provider.mcpSignIn.start", .object(target)) else { return problem = Store.shared.failure }
      guard let url = WebAddress.url(answer["authorizationUrl"]?.string) else { return problem = "This sign-in link is not a web address, so it was not opened." }
      page = url
      openURL(url)
    }
  }

  private func complete() {
    let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !address.isEmpty, !isBusy else { return }
    self.address = ""
    isBusy = true
    Task {
      defer { isBusy = false }
      // What was pasted holds a one-time code, so a failure does not repeat it.
      if await Store.shared.call(server, "provider.mcpSignIn.complete", .object(target.merging(["callbackUrl": .string(address)]) { $1 }), secret: true) != nil { done() } else { problem = "That did not work. Sign in again." }
    }
  }
}

/// What an agent wants to report to the makers of T3 Code, word for word, for the person to send or not.
struct FeedbackReport: Equatable {
  struct Line: Identifiable, Equatable {
    var id: Int
    var head: String
    var text: String?
  }

  var fields: [(name: String, value: String)]
  var outline: JSON?
  var conversation: JSON?
  var threadId: String
  var itemId: String

  static func == (a: Self, b: Self) -> Bool { a.itemId == b.itemId && a.outline == b.outline && a.fields.map(\.value) == b.fields.map(\.value) }

  init?(_ request: JSON?) {
    guard let request, let preview = request["preview"], let threadId = request["threadId"]?.string, let itemId = request["id"]?.string else { return nil }
    (self.threadId, self.itemId) = (threadId, itemId)
    let kinds = ["bug": "Bug", "confusing": "Confusing", "missing_capability": "Missing capability", "wrong_docs": "Wrong docs", "other": "Other"]
    let kind = preview["kind"]?.string ?? "other"
    fields = [
      ("Kind", kinds[kind] ?? kind), ("About", preview["subject"]?.string ?? ""), ("Expected", preview["expected"]?.string ?? ""),
      ("Happened", preview["actual"]?.string ?? ""), ("Did instead", preview["workaround"]?.string ?? ""),
    ].filter { !$0.1.isEmpty }
    outline = preview["trace"].flatMap { $0.isNull ? nil : $0 }
    conversation = request["conversationTrace"].flatMap { $0.isNull ? nil : $0 }
  }

  /// "Outline of 3 recent turns, no message text".
  static func summary(_ trace: JSON) -> String {
    let (turns, texts) = (trace["turns"]?.int ?? 0, textTurns(trace))
    let said = texts == 0 ? "no message text" : texts == 1 ? "message text of the last turn" : "message text of the last \(texts) turns"
    return "Outline of \(turns) recent \(turns == 1 ? "turn" : "turns"), \(said)" + (trace["truncated"]?.bool == true ? ", shortened to fit" : "")
  }

  static func textTurns(_ trace: JSON) -> Int { trace["textTurns"]?.int ?? 0 }

  static func lines(_ trace: JSON) -> [Line] {
    (trace["entries"]?.array ?? []).enumerated().map { index, entry in
      let what: String
      if entry["type"]?.string == "tool" {
        let time = entry["durationMs"]?.number.map { ($0 / 1000).formatted(.number.precision(.fractionLength($0 < 10_000 ? 1 : 0))) + " s" }
        what = [entry["tool"]?.string ?? "tool", entry["outcome"]?.string, time].compactMap(\.self).joined(separator: " · ")
      } else {
        what = "\(entry["type"]?.string == "user" ? "You" : "Agent") · \(entry["length"]?.int ?? 0) characters"
      }
      return Line(id: index, head: "Turn \(entry["turn"]?.int ?? 0) · \(what)", text: entry["text"]?.string)
    }
  }
}

struct FeedbackCard: View {
  let server: Server
  let report: FeedbackReport
  @State private var includesConversation = false
  @State private var showsOutline = false
  @State private var isSending = false
  @State private var problem: String?

  private var trace: JSON? { includesConversation ? report.conversation ?? report.outline : report.outline }

  var body: some View {
    Card {
      VStack(alignment: .leading, spacing: 10) {
        Label("Send this report to the T3 team?", systemImage: "bubble.left.and.exclamationmark.bubble.right").font(.headline)
        Text("This is everything that leaves your machine. Nothing is sent unless you choose Send.").font(.callout).foregroundStyle(.secondary)
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
          ForEach(report.fields, id: \.name) { field in
            GridRow {
              Text(field.name).foregroundStyle(.secondary)
              Text(field.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
        if let conversation = report.conversation {
          let turns = FeedbackReport.textTurns(conversation)
          Toggle(isOn: $includesConversation) {
            Text("Include the conversation")
            Text("Adds the text of your messages and the agent’s replies in the last \(turns == 1 ? "turn" : "\(turns) turns").")
          }
          .toggleStyle(.switch).controlSize(.small)
        }
        if let trace {
          DisclosureGroup(FeedbackReport.summary(trace), isExpanded: $showsOutline) {
            ScrollView {
              VStack(alignment: .leading, spacing: 4) {
                ForEach(FeedbackReport.lines(trace)) { line in
                  Text(line.head).foregroundStyle(.secondary)
                  if let text = line.text { Text(text) }
                }
              }
              .font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
          }
          .font(.callout)
        }
        if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout) }
        HStack {
          Spacer()
          Button("Don’t Send") { answer("decline") }
          Button("Send") { answer("send") }.buttonStyle(.glassProminent)
        }
        .controlSize(.large)
      }
    }
    .disabled(isSending)
  }

  private func answer(_ answer: String) {
    isSending = true
    problem = nil
    let payload: JSON = [
      "threadId": .string(report.threadId), "turnItemId": .string(report.itemId), "answer": .string(answer),
      "includeConversation": .bool(includesConversation && report.conversation != nil),
    ]
    Task {
      // Once it is answered, the card leaves with the request.
      if await Store.shared.call(server, "agentFeedback.answerRequest", payload) == nil { (isSending, problem) = (false, Store.shared.failure ?? "Could not send your answer. Try again.") }
    }
  }
}
