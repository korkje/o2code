import O2Core
import SwiftUI
import T3Kit

/// What the thread's banners and cards need that the app's thread model leaves out: secret requests
/// and why the last turn stopped. The thread is followed only while one of them is there to show.
@Observable final class ThreadWatch {
  private var items: [String: (item: JSON, isLocal: Bool)] = [:]
  private var runs: [String: JSON] = [:]
  private var recovery: JSON?

  var requests: [SecretRequest] {
    items.values.compactMap { SecretRequest($0.item, inherited: !$0.isLocal) }.sorted { $0.id < $1.id }
  }

  var limit: Banners.Limit? {
    Banners.limit(runs: Array(runs.values), items: items.values.filter(\.isLocal).map(\.item), recovery: recovery)
  }

  private func keep(_ item: JSON, isLocal: Bool) {
    guard let id = item["id"]?.string, ["secret_request", "error"].contains(item["type"]?.string ?? "") else { return }
    items[id] = (item, isLocal)
  }

  func take(_ event: JSON) {
    if event["kind"]?.string == "snapshot" {
      let projection = event["projection"] ?? .null
      items = [:]
      for row in projection["visibleTurnItems"]?.array ?? [] {
        if let item = row["item"] { keep(item, isLocal: row["visibility"]?.string == "local") }
      }
      runs = Dictionary((projection["runs"]?.array ?? []).compactMap { run in run["id"]?.string.map { ($0, run) } }, uniquingKeysWith: { $1 })
      recovery = projection["thread"]?["limitRecovery"]
    } else if let payload = event["event"]?["payload"] {
      switch event["event"]?["type"]?.string {
      case "turn-item.updated": keep(payload, isLocal: true)
      case "run.created", "run.updated": if let id = payload["id"]?.string { runs[id] = payload }
      case "thread.metadata-updated": if let value = payload["limitRecovery"] { recovery = value }
      default: break
      }
    }
  }

  func follow(_ threadID: String, _ connection: Connection) async {
    try? await connection.stream(ThreadDetail.method, ThreadDetail.request(threadID)) { events in
      for event in events { take(event) }
    }
  }
}

/// What a thread says above the message box about its agent: signed out, limited, out of date, and
/// any secret the agent asks for.
package struct AgentThreadBanners: View {
  let thread: ThreadModel
  @Environment(AppModel.self) private var model
  @State private var watch = ThreadWatch()

  package init(thread: ThreadModel) { self.thread = thread }

  private var server: Server? { model.server(thread.id.server) }

  private var isNeeded: Bool {
    thread.detail.entries.contains { $0.isLimit || $0.content == .secret }
  }

  package var body: some View {
    VStack(spacing: 8) {
      if let server {
        ForEach(watch.requests.filter { $0.status == "pending" }) { request in
          SecretRequestCard(server: server, request: request).id(request.id)
        }
        ForEach(thread.detail.entries.filter { $0.isLocal && $0.content == .feedbackRequest }) { entry in
          if let report = FeedbackReport(entry.request) { FeedbackCard(server: server, report: report).id(entry.id) }
        }
        SignInBanners(server: server, thread: thread)
        ProviderBanner(server: server, provider: server.shell.threads[thread.id.id]?.model?.agentId)
        if let limit = watch.limit { LimitBanner(server: server, threadID: thread.id.id, limit: limit) }
        ForEach(AgentsStudio.shared.requests) { SecretRequestCard(server: server, request: $0) }
        if let limit = AgentsStudio.shared.limit { LimitBanner(server: server, threadID: thread.id.id, limit: limit) }
      }
    }
    .task(id: server?.connection.map(ObjectIdentifier.init)) {
      if let server { await Store.shared.follow(server) }
    }
    .task(id: "\(isNeeded) \(server?.connection.map { "\(ObjectIdentifier($0))" } ?? "")") {
      if isNeeded, let connection = server?.connection { await watch.follow(thread.id.id, connection) }
    }
  }
}

/// Banners a person closed stay closed until the app quits, so another thread can't bring them back.
@Observable final class Dismissed {
  static let shared = Dismissed()
  var keys: Set<String> = []
}

struct Banner<Actions: View>: View {
  let symbol: String
  let title: String
  var message: String?
  var dismiss: (() -> Void)?
  @ViewBuilder let actions: () -> Actions

  var body: some View {
    Card {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: symbol).foregroundStyle(.orange).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 6) {
          VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            if let message { Text(message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
          }
          HStack(content: actions)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if let dismiss {
          Button("Dismiss", systemImage: "xmark", action: dismiss).labelStyle(.iconOnly).buttonStyle(.borderless)
        }
      }
    }
  }
}

/// The surface the app's own cards above the message box have.
struct Card<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    content()
      .padding(14).frame(maxWidth: .infinity, alignment: .leading)
      .glassEffect(.regular, in: .rect(cornerRadius: 20))
      .accessibilityElement(children: .contain)
  }
}

private struct ProviderBanner: View {
  let server: Server
  let provider: String?
  @Environment(AppModel.self) private var model

  var body: some View {
    if let provider, let found = Store.shared.provider(provider, of: server),
      let notice = Banners.notice(found, machine: server.name), !Dismissed.shared.keys.contains("\(server.id) \(notice.key)")
    {
      Banner(
        symbol: "exclamationmark.triangle.fill", title: notice.title, message: notice.message,
        dismiss: { Dismissed.shared.keys.insert("\(server.id) \(notice.key)") }
      ) {
        Button(notice.needsSetup ? "Set Up \(Driver.named(found.driver)?.label ?? found.driver)" : "Open Agent Settings") {
          Store.shared.scope = server.id
          Store.shared.selected = provider
          model.settingsPane = "agents"
          model.destination = .settings
        }
        if !notice.needsSetup { Button("Refresh") { Task { await Store.shared.refresh(server, provider: provider) } } }
      }
    }
  }
}

private struct LimitBanner: View {
  let server: Server
  let threadID: String
  let limit: Banners.Limit

  var body: some View {
    // The reset passes while the banner is up.
    TimelineView(.periodic(from: .now, by: 30)) { context in
      Banner(symbol: "gauge.with.dots.needle.100percent", title: limit.title(), message: limit.description(now: context.date)) {
        if limit.canSchedule, let reset = limit.resetAt {
          let isPast = reset <= context.date
          Button(limit.autoResume ? "Don’t Resume at Reset" : isPast ? "Resume Now" : "Resume at Reset") { change("autoResume", to: !limit.autoResume) }
          if !isPast { Button(limit.snooze ? "Wake Now" : "Snooze Until Reset") { change("snooze", to: !limit.snooze) } }
        }
        if limit.isWorkspaceLimit {
          Button("Copy Request for Admin") { copyText(Banners.adminRequest) }
            .help("Copies a message to send to whoever runs your ChatGPT workspace")
        }
      }
    }
  }

  private func change(_ key: String, to on: Bool) {
    guard let reset = limit.resetText else { return }
    let command: JSON = [
      "type": "thread.metadata.update", "commandId": .string(UUID().uuidString.lowercased()), "threadId": .string(threadID),
      "limitRecovery": .object(["runId": .string(limit.runID), "resetAt": .string(reset), key: .bool(on)]),
    ]
    Task { await Store.shared.call(server, "orchestration.dispatchCommand", command) }
  }
}

/// The requests on screen, which a key pasted in the message box goes to.
final class SecretTakers {
  static let shared = SecretTakers()
  private var takers: [(id: UUID, thread: Ref, take: (String) -> Bool)] = []

  func add(_ id: UUID, thread: Ref, _ take: @escaping (String) -> Bool) {
    remove(id)
    takers.append((id, thread, take))
  }

  func remove(_ id: UUID) { takers.removeAll { $0.id == id } }

  /// The latest request with an empty field gets it.
  func take(_ value: String, in thread: Ref) -> Bool {
    takers.reversed().contains { $0.thread == thread && $0.take(value) }
  }
}

/// An agent asking for a secret. What is typed goes to the machine and is forgotten here.
struct SecretRequestCard: View {
  let server: Server
  let request: SecretRequest
  @State private var id = UUID()
  @State private var values: [String: String] = [:]
  @FocusState private var focused: String?
  @State private var failure: String?
  @State private var isSending = false

  var body: some View {
    Card {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Image(systemName: "key.fill").foregroundStyle(.secondary).accessibilityHidden(true)
          Text(request.label).font(.headline)
          Spacer()
          if request.status == "pending" {
            Label(request.toFile ? "Agent access for 24h" : "Hidden from agent", systemImage: request.toFile ? "clock" : "eye.slash")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        if !request.reason.isEmpty { Text(request.reason).font(.callout).textSelection(.enabled) }
        if let link = request.link, let host = link.host() {
          Link("Open \(host)", destination: link).help(link.absoluteString)
        }
        if let outcome = request.outcome {
          Label(outcome, systemImage: request.status == "saved" ? "checkmark.circle" : "info.circle").foregroundStyle(.secondary)
        } else {
          form
        }
      }
    }
    .onAppear {
      if request.outcome == nil { SecretTakers.shared.add(id, thread: Ref(server: server.id, id: request.threadID), take) }
    }
    .onDisappear {
      SecretTakers.shared.remove(id)
      values = [:]
    }
  }

  @ViewBuilder private var form: some View {
    ForEach(request.inputs) { input in
      VStack(alignment: .leading, spacing: 3) {
        Text(input.label).font(.callout)
        Group {
          if input.secret {
            SecureField(input.label, text: binding(input.key), prompt: Text(input.placeholder))
          } else {
            TextField(input.label, text: binding(input.key), prompt: Text(input.placeholder))
          }
        }
        .labelsHidden().textFieldStyle(.roundedBorder).focused($focused, equals: input.key).onSubmit(save)
      }
    }
    if let failure { Label(failure, systemImage: "exclamationmark.triangle").font(.callout) }
    HStack {
      Text(request.privacyNote).font(.caption).foregroundStyle(.secondary)
      Spacer()
      if isSending { ProgressView().controlSize(.small) }
      Button("Decline") { send(request.decline) }.disabled(isSending)
      Button("Save Securely", action: save).buttonStyle(.borderedProminent).disabled(isSending || request.answer(values) == nil)
    }
  }

  private func binding(_ key: String) -> Binding<String> {
    Binding(get: { values[key, default: ""] }, set: { values[key] = $0 })
  }

  private func take(_ value: String) -> Bool {
    guard !isSending, let key = request.emptySecret(values) else { return false }
    failure = nil
    values[key] = value
    focused = key
    return true
  }

  private func save() {
    guard let answer = request.answer(values) else { return }
    values = [:]
    send(answer)
  }

  private func send(_ answer: JSON) {
    failure = nil
    isSending = true
    Task {
      defer { isSending = false }
      do {
        guard let connection = server.connection else { throw ConnectionError.unanswered }
        _ = try await connection.call("secrets.answerRequest", answer, limit: .seconds(60))
      } catch {
        failure = SecretRequest.failure(error)
      }
    }
  }
}
