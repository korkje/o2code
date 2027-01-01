import O2Core
import SwiftUI
import T3Kit

/// The details card's row: what is left of the open thread's provider. Shown when T3's setting
/// for the row is on.
struct CardRow: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  private let store = UsageStore.shared
  @State private var expanded: Bool?
  private var showUsed: Bool { Choices.shared.showsUsedLimits }
  @State private var asking = false

  private struct Line: Identifiable {
    var id: String
    var label: String
    var account: String?
    var remaining: Int
    var pace: Pace?
    var paceRemaining: Int?
    var resetsAt: Date?
    /// The general weekly allowance, which stands for the others while they are folded away.
    var isWeekly: Bool
  }

  var body: some View {
    let server = model.server(thread.serverId)
    // The row is there even when empty, so it can notice the server.
    VStack(alignment: .leading, spacing: 0) {
      if let server, server.status == .online, let choice = thread.model {
        TimelineView(.periodic(from: .now, by: 60)) { time in content(server, choice, now: time.date) }
      }
    }
    .task(id: server?.connection.map(ObjectIdentifier.init)) {
      if let server { store.follow(server) }
    }
    // A studio run cannot click the Set Up button.
    .onChange(of: store.anchor) { if AppModel.isStudio, store.anchor == "card-setup" { asking = true } }
    .sheet(isPresented: $asking) {
      AccessSheet(prompts: prompts) { asking = false }.environment(model)
    }
  }

  private var prompts: [AccessPrompt] {
    guard let server = model.server(thread.serverId), let choice = thread.model,
      let agent = store.facts[server.id]?.providers.first(where: { $0.instanceId == choice.agentId })
    else { return [] }
    return [AccessPrompt(serverId: server.id, serverName: server.name, instanceId: agent.instanceId, driver: agent.driver)]
  }

  @ViewBuilder private func content(_ server: Server, _ choice: ModelChoice, now: Date) -> some View {
    if let environment = store.limitEnvironments([server]).first,
      let provider = environment.providers.first(where: { $0.instanceId == choice.agentId })
    {
      let limits = LimitRules.cardLimits(choice.agentId, in: environment, model: choice.model, now: now)
      let quotas = LimitRules.threadQuotas(choice.agentId, environment.sources)
      let lines = lines(limits, quotas, provider.driver, now: now)
      if case .own(let own) = limits, own.needsUsageAccess {
        HStack {
          Label("Limits", systemImage: "gauge.with.dots.needle.33percent")
          Spacer()
          Button("Set Up…") { asking = true }.buttonStyle(.bordered).controlSize(.small)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
      } else if case .own(let own) = limits, let notice = LimitRules.notice(own), quotas.isEmpty {
        Button(action: openUsage) {
          HStack {
            Label("Limits", systemImage: "gauge.with.dots.needle.33percent")
            Spacer()
            Text("Unavailable").foregroundStyle(.secondary)
          }
        }
        .help(notice).accessibilityHint(notice)
      } else if !lines.isEmpty {
        group(lines, provider)
      }
    }
  }

  private func lines(
    _ limits: LimitRules.CardLimits?, _ quotas: [(id: String, account: String, window: LimitWindow)], _ driver: String, now: Date
  ) -> [Line] {
    func line(_ window: LimitWindow, id: String, account: String? = nil) -> Line {
      Line(
        id: id, label: window.label, account: account, remaining: LimitRules.remaining(window), pace: LimitRules.pace(window, now: now),
        paceRemaining: LimitRules.paceRemaining(window, now: now), resetsAt: window.resetsAt,
        isWeekly: window.kind == .weekly && (account != nil || driver != "claudeAgent" || window.id == "seven_day"))
    }
    var lines: [Line] = []
    switch limits {
    case .own(let own) where LimitRules.notice(own) == nil:
      lines = own.windows.map { line($0, id: "\($0.kind.rawValue):\($0.id)") }
    case .pool(let windows):
      lines = windows.map { driver, window in
        Line(
          id: "\(window.kind.rawValue):\(window.id)", label: window.label, account: nil, remaining: window.remaining, pace: window.pace,
          paceRemaining: window.paceRemaining, resetsAt: window.resets.first { $0.at > now }?.at,
          isWeekly: window.kind == .weekly && (driver != "claudeAgent" || window.id == "seven_day"))
      }
    default: break
    }
    return lines + quotas.map { line($0.window, id: $0.id, account: $0.account) }
  }

  private func group(_ lines: [Line], _ provider: LimitProvider) -> some View {
    let weekly = lines.first(where: \.isWeekly)
    // With a weekly allowance the rest is folded away until asked for, as in T3.
    let open = expanded ?? (weekly == nil)
    let summary = weekly.map { [$0] } ?? (lines.count > 3 ? Array(lines.prefix(2)) : lines)
    let name = provider.displayName?.trimmingCharacters(in: .whitespaces) ?? ""
    let title = name.isEmpty ? LimitRules.name(of: provider.driver) : name
    return VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(Motion.fold) { expanded = !open }
      } label: {
        HStack(spacing: 8) {
          AgentMark(driver: provider.driver, name: title).frame(width: 14, height: 14).frame(width: 18)
          Text(title).lineLimit(1)
          if !open, let weekly { Text(weekly.label).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
          Spacer(minLength: 4)
          if !open {
            ForEach(summary) { line in
              Text("\(LimitRules.shown(line.remaining, used: showUsed))%").monospacedDigit().foregroundStyle(tone(line))
                .accessibilityLabel("\(line.label) \(LimitRules.amount(line.remaining, used: showUsed))")
            }
            if lines.count > summary.count, weekly == nil { Text("+\(lines.count - summary.count)").foregroundStyle(.secondary) }
          }
          Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0))
        }
        .contentShape(.rect)
      }
      .accessibilityLabel("\(title) usage limits")
      .accessibilityValue(open ? "Expanded" : summary.map { "\($0.label) \(LimitRules.amount($0.remaining, used: showUsed))" }.joined(separator: ", "))
      if open {
        ForEach(lines) { line in
          Button(action: openUsage) {
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                Text(line.account.map { "\($0) · \(line.label)" } ?? line.label).lineLimit(1)
                Spacer(minLength: 4)
                if line.pace == .ahead { Image(systemName: Pace.ahead.symbol).foregroundStyle(.orange) }
                Text(LimitRules.amount(line.remaining, used: showUsed)).monospacedDigit().foregroundStyle(tone(line))
              }
              .font(.callout)
              LimitBar(remaining: line.remaining, evenPace: line.paceRemaining, height: 4, used: showUsed)
            }
          }
          .help(detail(line))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(line.account.map { "\($0), \(line.label)" } ?? line.label)
          .accessibilityValue("\(LimitRules.amount(line.remaining, used: showUsed)). \(detail(line))")
          .accessibilityHint("Opens usage limits")
          .accessibilityAddTraits(.isButton)
        }
      }
    }
  }

  private func tone(_ line: Line) -> AnyShapeStyle {
    line.remaining <= 10 ? AnyShapeStyle(.red) : line.remaining <= 20 || line.pace == .ahead ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary)
  }

  private func detail(_ line: Line) -> String {
    var parts: [String] = []
    if let pace = line.pace, let left = line.paceRemaining { parts.append("\(pace.short) · \(left)% of the window left") }
    if let at = line.resetsAt {
      parts.append("Resets in \(LimitRules.duration(at.timeIntervalSinceNow)) · \(at.formatted(date: .abbreviated, time: .shortened))")
    }
    return parts.joined(separator: "\n")
  }

  private func openUsage() {
    store.metric = .limits
    model.destination = .page(.usage)
  }
}
