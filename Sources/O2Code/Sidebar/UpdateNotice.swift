import AppKit
import O2Core
import SwiftUI
import T3Kit

/// Tells at the bottom of the sidebar that O2 Code or an agent has a newer version.
struct UpdateNotice: View {
  @Environment(AppModel.self) private var model
  @Environment(\.appearsActive) private var isActive
  @State private var state = UpdateCheck.shared
  private var app: AppUpdate { .shared }

  var body: some View {
    let agents = state.agents(model)
    VStack(spacing: 0) {
      if let notice = notice(agents) {
        Button {
          if app.phase == .ready { app.restart() } else { state.isOpen.toggle() }
        } label: {
          HStack(spacing: 6) {
            if notice.symbol == nil { ProgressView().controlSize(.small) } else { Image(systemName: notice.symbol!) }
            Text(notice.title).lineLimit(1)
            Spacer(minLength: 0)
            if case .building(let part?) = app.phase { Text(part, format: .percent.precision(.fractionLength(0))).foregroundStyle(.secondary).monospacedDigit() }
          }
          .font(.callout).foregroundStyle(isActive ? .primary : .tertiary).padding(.horizontal, 12).frame(height: 30).contentShape(.capsule)
        }
        // Not the interactive kind, which ignores fades here and is suddenly there.
        .buttonStyle(.plain).glassEffect(.regular, in: .capsule)
        .popover(isPresented: $state.isOpen, arrowEdge: .trailing) { UpdateDetails().environment(model) }
        .padding(.horizontal, 10).padding(.top, 6)
        .transition(.opacity)
      }
    }
    .animation(Motion.move, value: notice(agents)?.title)
  }

  /// Without a symbol something is under way.
  private func notice(_ agents: [UpdateCheck.Machine]) -> (title: String, symbol: String?)? {
    let all = agents.flatMap(\.updates)
    let running = all.filter(\.isRunning)
    switch app.phase {
    case .ready: return ("Restart to Update", "arrow.clockwise.circle")
    case .downloading: return ("Downloading Update…", nil)
    case .building: return ("Building Update…", nil)
    case .failed: return ("Update Failed", "exclamationmark.triangle")
    case .idle: break
    }
    if let first = running.first { return (Set(running.map(\.driver)).count == 1 ? "Updating \(first.name)…" : "Updating Agents…", nil) }
    let isNew = app.news.map { !state.isPutOff($0.latest) } ?? false
    let newAgents = agents.flatMap { machine in machine.updates.filter { !state.isPutOff(machine.key($0)) } }
    if isNew { return ("Update Available", "arrow.down.circle") }
    guard let first = newAgents.first else { return nil }
    return (Set(newAgents.map(\.driver)).count == 1 ? "\(first.name) Update Available" : "\(newAgents.count) Agent Updates", "arrow.down.circle")
  }
}

/// What is new, and the buttons that get it.
private struct UpdateDetails: View {
  @Environment(AppModel.self) private var model
  private var state: UpdateCheck { .shared }
  private var app: AppUpdate { .shared }

  var body: some View {
    let machines = state.agents(model)
    VStack(alignment: .leading, spacing: 16) {
      if app.news != nil || app.phase != .idle { own }
      ForEach(machines) { machine in
        section(model.servers.count > 1 ? "Agents on \(machine.server.name)" : "Agents", isBusy: machine.updates.allSatisfy(\.isRunning), action: "Update") {
          state.update(machine)
        } content: {
          ForEach(machine.updates) { row($0, machine) }
        }
      }
      if !machines.isEmpty { note("Threads that are running keep the version they started with.") }
      HStack {
        Spacer()
        Button("Later") { state.putOff(machines) }.help("Hides this until there is something newer")
      }
    }
    .padding(16).frame(width: 340)
  }

  private var own: some View {
    section("O2 Code", isBusy: false, action: app.isBusy ? "Cancel" : isFailed ? "Try Again" : app.phase == .ready ? "Restart" : "Update") {
      if app.isBusy { app.cancel() } else if app.phase == .ready { app.restart() } else { Task { await app.get() } }
    } content: {
      if case .failed(let reason) = app.phase {
        Label(reason, systemImage: "exclamationmark.triangle").textSelection(.enabled)
        if app.release == nil, let log = app.log {
          Button("Show Log") { if !AppModel.isStudio { NSWorkspace.shared.activateFileViewerSelecting([log]) } }.controlSize(.small)
        }
      }
      if app.isBusy {
        if case .building(let part?) = app.phase { ProgressView(value: part) } else { ProgressView().progressViewStyle(.linear) }
      }
      if let news = app.news {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(news.changes.prefix(8).enumerated()), id: \.offset) { change in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
              Text(change.element).fixedSize(horizontal: false, vertical: true)
            }
          }
          if news.count > 8 { Text("and \(news.count - 8) more").foregroundStyle(.secondary) }
        }
        .font(.callout)
      }
      if app.release == nil, app.phase != .ready { note("O2 Code is built on this Mac, which can take a few minutes. You can keep working.") }
    }
  }

  private var isFailed: Bool { if case .failed = app.phase { true } else { false } }

  private func note(_ text: String) -> some View {
    Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }

  private func section(
    _ title: String, isBusy: Bool, action: String, run: @escaping () -> Void, @ViewBuilder content: () -> some View
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(title).font(.headline)
        Spacer()
        if isBusy { ProgressView().controlSize(.small) } else { Button(action, action: run).accessibilityLabel("\(action) \(title)") }
      }
      content()
    }
  }

  @ViewBuilder private func row(_ update: AgentUpdate, _ machine: UpdateCheck.Machine) -> some View {
    HStack {
      Text(update.name)
      Spacer()
      if update.isRunning { Text("Updating…") } else { Text([update.current, update.latest].compactMap(\.self).joined(separator: " → ")).monospacedDigit().foregroundStyle(.secondary) }
    }
    .font(.callout)
    if !update.isRunning, let problem = state.problems[machine.key(update)] ?? update.problem {
      Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// What the person has put off, asked for or is waiting for.
@Observable final class UpdateCheck {
  struct Machine: Identifiable {
    let server: Server
    let updates: [AgentUpdate]
    var id: Server.ID { server.id }
    func key(_ update: AgentUpdate) -> String { "\(server.id) \(update.id)" }
  }

  static let shared = UpdateCheck()
  var isOpen = false
  /// What came of Check for Updates.
  var answer: (title: String, message: String, canUpdate: Bool)?
  private(set) var problems: [String: String] = [:]
  private var updating: Set<String> = []
  private var putOff = Set(AppModel.isStudio ? [] : UserDefaults.standard.stringArray(forKey: "updatesPutOff") ?? []) {
    didSet { if !AppModel.isStudio { UserDefaults.standard.set(Array(putOff), forKey: "updatesPutOff") } }
  }
  /// Reports a studio step made up, by machine.
  var madeUp: [JSON]?

  func isPutOff(_ key: String) -> Bool { putOff.contains(key) }

  func agents(_ model: AppModel) -> [Machine] {
    model.servers.compactMap { server in
      let found = madeUp.map(AgentUpdate.list) ?? server.agentUpdates
      let updates = found.map { update in
        updating.contains(Machine(server: server, updates: []).key(update)) ? update.running : update
      }
      return updates.isEmpty ? nil : Machine(server: server, updates: updates)
    }
  }

  func putOff(_ machines: [Machine]) {
    // Only what is still offered is worth remembering.
    putOff = Set(machines.flatMap { machine in machine.updates.map(machine.key) } + [AppUpdate.shared.news?.latest].compactMap(\.self))
    AppUpdate.shared.forgetFailure()
    isOpen = false
  }

  func update(_ machine: Machine) {
    for update in machine.updates where !update.isRunning {
      let key = machine.key(update)
      problems[key] = nil
      updating.insert(key)
      Task {
        problems[key] = await machine.server.update(update)
        updating.remove(key)
      }
    }
  }

  func run(_ model: AppModel) async {
    putOff = []
    // T3 keeps what it knows about versions for an hour, unless it is told to look again.
    for server in model.servers where server.status == .online {
      Task { _ = try? await server.connection?.call("server.refreshProviders", ["refreshModels": true], limit: .seconds(120)) }
    }
    do {
      try await AppUpdate.shared.check()
      if AppUpdate.shared.phase == .ready {
        answer = ("An update is ready", "You get it when O2 Code restarts.", false)
      } else if let news = AppUpdate.shared.news {
        answer = ("An update is available for O2 Code", AppUpdate.shared.release.map { "Version \(news.latest) is out, and you have \($0)." }
          ?? "It has \(news.count) \(news.count == 1 ? "change" : "changes") since your version.", !AppUpdate.shared.isBusy)
      } else {
        answer = ("O2 Code is up to date", "Newer versions of your agents show at the bottom of the sidebar.", false)
      }
    } catch {
      answer = ("Could not check for updates", error.localizedDescription, false)
    }
  }
}

/// The answer to Check for Updates.
struct UpdateAnswer: ViewModifier {
  @State private var state = UpdateCheck.shared

  func body(content: Content) -> some View {
    content.alert(
      state.answer?.title ?? "", isPresented: .init(get: { state.answer != nil }, set: { if !$0 { state.answer = nil } }), presenting: state.answer
    ) { answer in
      if answer.canUpdate {
        Button("Later", role: .cancel) {}
        Button("Update") { Task { await AppUpdate.shared.get() } }.keyboardShortcut(.defaultAction)
      } else {
        Button("OK") {}
      }
    } message: { Text($0.message) }
  }
}
