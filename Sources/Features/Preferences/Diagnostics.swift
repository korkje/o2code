import AppKit
import O2Core
import SwiftUI
import T3Kit

/// What a server is doing: its processes, its connection, its versions and its logs.
struct DiagnosticsPane: View {
  var body: some View {
    Pane(reach: .one) { servers in
      if let server = servers.first { ServerDiagnostics(server: server).id(server.id) }
    }
  }
}

private struct ServerDiagnostics: View {
  let server: Server
  @State private var config: JSON?
  @State private var processes: JSON?
  @State private var traces: JSON?
  @State private var resources: JSON?
  @State private var response: Double?
  @State private var failure: String?
  @State private var isLoading = false
  @State private var stopping: JSON?

  private var store: Store { .shared }

  private static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development" }
  private static var system: String {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
  }

  private var state: String {
    switch server.status {
    case .online: "Connected"
    case .connecting: "Connecting"
    case .offline(let reason): "Offline: \(reason)"
    }
  }

  var body: some View {
    Page {
      Section("Connection") {
        LabeledContent("Status", value: state).id("diagnostics")
          .task(id: server.connection.map(ObjectIdentifier.init)) { await load() }
        LabeledContent("Address") { Text(server.address).textSelection(.enabled) }
        if let response { LabeledContent("Response time", value: Report.duration(response, locale: .current)) }
        if let failure { Label(failure, systemImage: "exclamationmark.triangle") }
      }
      Section("Versions") {
        LabeledContent("This app", value: Self.appVersion)
        LabeledContent("This Mac", value: Self.system)
        LabeledContent("T3 Code on \(server.name)", value: config?["environment"]?["serverVersion"]?.string ?? "Unknown")
        LabeledContent {
          Button("Copy Report") { copy() }
        } label: {
          Text("Report")
          Text("Versions, states and counts to paste into a bug report. No names, addresses, paths or messages.")
        }
      }
      Section {
        processRows
      } header: {
        HStack {
          Text("Processes")
          Spacer()
          if isLoading { ProgressView().controlSize(.small) }
          Button("Refresh") { Task { await load() } }.disabled(isLoading)
        }
      }
      traceSections
      logs
    }
  }

  @ViewBuilder private var processRows: some View {
    if let resources {
      let used = 1 - (resources["availableMemoryBytes"]?.number ?? 0) / max(1, resources["totalMemoryBytes"]?.number ?? 1)
      LabeledContent("Machine", value: "\(Int(((resources["cpuUtilization"]?.number ?? 0) * 100).rounded()))% CPU, \(Int((used * 100).rounded()))% memory")
    }
    if let message = processes?["error"]?["value"]?["message"]?.string { Label(message, systemImage: "exclamationmark.triangle") }
    let list = processes?["processes"]?.array ?? []
    if list.isEmpty, processes != nil { Text("No processes running for T3 Code.").foregroundStyle(.secondary) }
    ForEach(Array(list.prefix(100).enumerated()), id: \.offset) { _, process in
      LabeledContent {
        Text(String(format: "%.1f%%", process["cpuPercent"]?.number ?? 0)).monospacedDigit()
        Text(Space.bytes(process["rssBytes"]?.number ?? 0)).monospacedDigit().frame(minWidth: 72, alignment: .trailing)
        Menu("Actions") {
          Button("Interrupt") { signal(process, "SIGINT") }
          Button("Force Quit…") { stopping = process }
        }
        .fixedSize()
      } label: {
        Text(Report.program(process)).padding(.leading, CGFloat(process["depth"]?.int ?? 0) * 12)
        Text("\(process["pid"]?.int ?? 0) · \(process["elapsed"]?.string ?? "")").padding(.leading, CGFloat(process["depth"]?.int ?? 0) * 12)
      }
      .help(process["command"]?.string ?? "")
    }
    .confirmationDialog(
      "Force quit process \(stopping?["pid"]?.int ?? 0)?", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }),
      presenting: stopping
    ) { process in
      Button("Force Quit", role: .destructive) { signal(process, "SIGKILL") }
    } message: { _ in
      Text("The process can’t clean up after itself.")
    }
  }

  @ViewBuilder private var traceSections: some View {
    if let traces {
      let count = { (key: String) in traces[key]?.int ?? 0 }
      Section("Traces") {
        LabeledContent("Spans", value: count("recordCount").formatted())
        LabeledContent("Failures", value: count("failureCount").formatted())
        LabeledContent("Slow spans", value: count("slowSpanCount").formatted())
        LabeledContent("Parse errors", value: count("parseErrorCount").formatted())
      }
      list("Latest Failures", traces["latestFailures"], title: "name") { item in
        [item["cause"]?.string, item["durationMs"]?.number.map { Report.duration($0, locale: .current) }].compactMap(\.self).joined(separator: " · ")
      }
      list("Most Common Failures", traces["commonFailures"], title: "name") { item in
        "\(item["count"]?.int ?? 0) times · \(item["cause"]?.string ?? "")"
      }
      list("Latest Warnings and Errors", traces["latestWarningAndErrorLogs"], title: "message") { item in
        item["level"]?.string ?? ""
      }
    }
  }

  @ViewBuilder private func list(_ header: String, _ items: JSON?, title: String, detail: @escaping (JSON) -> String) -> some View {
    let items = items?.array ?? []
    if !items.isEmpty {
      Section(header) {
        DisclosureGroup("\(items.count) shown") {
          ForEach(Array(items.prefix(20).enumerated()), id: \.offset) { _, item in
            VStack(alignment: .leading) {
              Text(item[title]?.string ?? "").lineLimit(2)
              Text(detail(item)).foregroundStyle(.secondary).lineLimit(3)
            }
            .textSelection(.enabled)
          }
        }
      }
    }
  }

  @ViewBuilder private var logs: some View {
    if let path = config?["observability"]?["logsDirectoryPath"]?.string {
      Section("Logs") {
        LabeledContent {
          Button("Copy Path") { Outside.copy(path) }
          if server.isThisMac {
            Button("Show in Finder") { Outside.reveal(path) }
          }
        } label: {
          Text("Logs folder")
          Text(path).textSelection(.enabled)
        }
      }
    }
  }

  private func copy() {
    let facts = [
      ("App version", Self.appVersion), ("This Mac", Self.system), ("Server is this Mac", server.isThisMac ? "yes" : "no"),
      ("Connection", server.status == .online ? "connected" : "not connected"),
      ("Response time", response.map { Report.duration($0, locale: Locale(identifier: "en_US")) } ?? "unknown"), ("Projects", "\(server.shell.projects.count)"),
      ("Threads", "\(server.shell.threads.count)"),
    ]
    Outside.copy(Report.text(facts: facts, config: config ?? [:], processes: processes, traces: traces))
  }

  private func signal(_ process: JSON, _ signal: String) {
    let payload: JSON = ["pid": process["pid"] ?? .null, "startTimeMs": process["startTimeMs"] ?? .null, "signal": .string(signal)]
    Task {
      if let result = await store.call(server, "server.signalProcess", payload), result["signaled"]?.bool != true {
        store.failure = "Could not send the signal. The process may already have exited."
      }
      await load()
    }
  }

  private func load() async {
    guard server.status == .online, let connection = server.connection else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      let start = ContinuousClock.now
      config = try await connection.call("server.getConfig", [:], limit: .seconds(30))
      let took = (ContinuousClock.now - start).components
      response = Double(took.seconds) * 1000 + Double(took.attoseconds) / 1e15
      processes = try await connection.call("server.getProcessDiagnostics", [:], limit: .seconds(30))
      resources = try await connection.call("server.getHostResources", [:], limit: .seconds(30))
      traces = try await connection.call("server.getTraceDiagnostics", [:], limit: .seconds(60))
      failure = nil
    } catch {
      failure = Failures.describe(error)
    }
  }
}
