import O2Core
import SwiftUI
import T3Kit

/// The usage page: tokens, cost and limits of the connected machines.
struct UsagePage: View {
  @Environment(AppModel.self) private var model
  @Bindable private var store = UsageStore.shared
  @State private var showsProgress = false

  private struct LoadKey: Hashable {
    var period: Period
    var generation: Int
    var servers: [ServerKey]
  }

  private struct Waiting: Hashable {
    var period: Period
    var isOver: Bool
  }

  private struct ServerKey: Hashable {
    var id: Server.ID
    var connection: ObjectIdentifier?
    var online: Bool
    /// Nil until the server's settings have arrived; loading waits for them.
    var scan: String?
  }

  private var servers: [Server] { store.servers(in: model) }

  private var loadKey: LoadKey {
    LoadKey(
      period: store.period, generation: store.generation,
      servers: servers.map { server in
        let fact = store.facts[server.id]
        return ServerKey(
          id: server.id, connection: server.connection.map(ObjectIdentifier.init), online: server.status == .online,
          scan: fact?.loaded == true ? fact?.scanKey : nil)
      })
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          content
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: store.anchor, initial: true) {
          // The hourly or daily table takes the model table's place.
          if let anchor = store.anchor { proxy.scrollTo(anchor == "time" ? "models" : anchor, anchor: .top) }
        }
      }
    }
    .task(id: model.servers.map { $0.connection.map(ObjectIdentifier.init) }) {
      for server in model.servers { store.follow(server) }
    }
    .task(id: loadKey) { await load() }
    // The old figures stay for a moment, and the new ones replace them when they are whole.
    .task(id: Waiting(period: store.period, isOver: store.isReady(servers))) {
      if store.shown != store.period, !store.isReady(servers) { try? await Task.sleep(for: .milliseconds(700)) }
      if !Task.isCancelled { store.show() }
    }
    // Most reads are over before a spinner would say anything.
    .task(id: store.isReading(servers)) {
      let isReading = store.isReading(servers)
      if isReading { try? await Task.sleep(for: .milliseconds(700)) }
      if !Task.isCancelled { showsProgress = isReading }
    }
    .task(id: [loadKey.servers.map { $0.online && $0.scan != nil }, [store.metric == .limits]]) {
      guard store.metric == .limits else { return }
      await withTaskGroup(of: Void.self) { group in
        for server in servers { group.addTask { await store.refreshLimits(server, fresh: false) } }
      }
    }
    .onExitCommand { model.goBack() }
    .sheet(item: $store.sheet) { sheet in
      switch sheet {
      case .model(let key): ModelSheet(id: key).environment(model)
      case .prices(let adding): PricesSheet(adding: adding).environment(model)
      }
    }
  }

  private func load() async {
    let ready = servers.filter { store.facts[$0.id]?.loaded == true }
    await withTaskGroup(of: Void.self) { group in
      for server in ready { group.addTask { await store.load(server) } }
    }
  }

  // MARK: Header

  private var header: some View {
    VStack(spacing: 10) {
      HStack(spacing: 10) {
        machineMenu
        if store.metric != .limits { providerMenu }
        Spacer(minLength: 8)
        if store.metric != .limits {
          Text(Window(store.shown).label).foregroundStyle(.secondary).lineLimit(1)
        }
        Button(store.metric == .limits ? "Refresh Limits" : "Refresh Usage", systemImage: "arrow.clockwise") {
          Task { await store.refresh(servers) }
        }
        .labelStyle(.iconOnly).buttonStyle(.borderless).keyboardShortcut("r")
        .help(store.metric == .limits ? "Refresh limits" : "Refresh usage")
        // The spinner stands where the button was, so nothing moves.
        .opacity(isBusy ? 0 : 1).disabled(isBusy)
        .overlay { if isBusy { ProgressView().controlSize(.small).help(progress ?? "").accessibilityLabel(progress ?? "Updating") } }
      }
      ViewThatFits(in: .horizontal) {
        HStack {
          metricPicker.pickerStyle(.segmented).fixedSize()
          Spacer(minLength: 16)
          if store.metric != .limits { periodPicker.pickerStyle(.segmented).fixedSize() }
        }
        HStack {
          metricPicker.pickerStyle(.menu).fixedSize()
          Spacer(minLength: 16)
          if store.metric != .limits { periodPicker.pickerStyle(.menu).fixedSize() }
        }
      }
    }
    .padding(.horizontal, 20).padding(.vertical, 12)
  }

  private var metricPicker: some View {
    Picker("Show", selection: $store.metric) {
      ForEach(Metric.allCases, id: \.self) { Text($0.label).tag($0) }
    }
    .labelsHidden().accessibilityLabel("Usage metric")
  }

  private var periodPicker: some View {
    Picker("Period", selection: $store.period) {
      ForEach(Period.allCases, id: \.self) { Text($0.label).tag($0) }
    }
    .labelsHidden().accessibilityLabel("Usage period")
  }

  private var machineMenu: some View {
    let all = model.servers
    let chosen = servers
    let title = chosen.count == all.count ? "All Machines" : chosen.count == 1 ? chosen[0].name : "\(chosen.count) Machines"
    return Menu(title, systemImage: "desktopcomputer") {
      Toggle("All Machines", isOn: Binding(get: { store.selected == nil }, set: { _ in store.selected = nil }))
      Divider()
      ForEach(all) { server in
        Toggle(
          server.status == .online ? server.name : "\(server.name) (offline)",
          isOn: Binding(
            get: { store.selected?.contains(server.id) ?? true },
            set: { on in
              var next = store.selected ?? Set(all.map(\.id))
              if on { next.insert(server.id) } else { next.remove(server.id) }
              store.selected = next.count == all.count ? nil : next
            }))
      }
      Divider()
      Button("Model Prices…") { store.sheet = .prices(adding: nil) }
    }
    .fixedSize()
  }

  private var providerMenu: some View {
    let known = Provider.allCases.filter { provider in
      servers.contains { store.reading($0)?.summary?.buckets.contains { $0.provider == provider } == true }
    }
    let shown = known.filter { !store.hidden.contains($0) }
    let title =
      shown.count == known.count ? "All Providers" : shown.isEmpty ? "No Providers" : shown.count == 1 ? shown[0].label : "\(shown.count) Providers"
    return Menu(title, systemImage: "line.3.horizontal.decrease") {
      Toggle("All Providers", isOn: Binding(get: { store.hidden.isEmpty }, set: { store.hidden = $0 ? [] : Set(known) }))
      Divider()
      ForEach(known, id: \.self) { provider in
        Toggle(
          provider.label,
          isOn: Binding(
            get: { !store.hidden.contains(provider) },
            set: { on in if on { store.hidden.remove(provider) } else { store.hidden.insert(provider) } }))
      }
    }
    .fixedSize().disabled(known.isEmpty)
  }

  private var isBusy: Bool { showsProgress && progress != nil }

  private var progress: String? {
    let online = servers.filter { $0.status == .online }
    let waiting = online.filter { store.reading($0)?.loading == true }
    let updating = Set(
      waiting.flatMap { store.reading($0)?.summary?.sources.filter(\.refreshing).map(\.fingerprint.provider) ?? [] })
    if waiting.isEmpty { return nil }
    if updating.count == 1 { return "Updating \(updating.first!.label)…" }
    if updating.count > 1 { return "Updating \(updating.count) providers…" }
    return servers.count == 1 ? "Updating…" : waiting.count == 1 ? "Updating \(waiting[0].name)…" : "Updating \(waiting.count) machines…"
  }

  // MARK: Content

  @ViewBuilder private var content: some View {
    let what = store.metric == .limits ? "limits" : "usage"
    let prompts = store.accessPrompts(servers)
    if model.servers.isEmpty {
      empty("No Machines", "desktopcomputer", "Connect a machine to see \(what).")
    } else if servers.isEmpty {
      empty("No Machines Selected", "desktopcomputer", "Select a machine to see \(what).")
    } else if !prompts.isEmpty {
      AccessQuestion(prompts: prompts)
    } else {
      VStack(alignment: .leading, spacing: 24) {
        Problems(servers: servers)
        if store.metric == .limits { LimitsView(servers: servers) } else { OverviewView(servers: servers) }
      }
    }
  }

  private func empty(_ title: String, _ symbol: String, _ text: String) -> some View {
    ContentUnavailableView(title, systemImage: symbol, description: Text(text)).frame(maxWidth: .infinity).padding(.top, 60)
  }
}

/// What keeps the figures from being whole: machines that are offline or failed, and what T3 said
/// about its sources.
private struct Problems: View {
  let servers: [Server]
  private let store = UsageStore.shared

  var body: some View {
    let limits = store.metric == .limits
    let merged = limits ? MergedUsage() : Merge.usage(store.usage(servers))
    let answered = servers.contains { $0.status == .online && store.reading($0)?.summary != nil }
    VStack(alignment: .leading, spacing: 8) {
      ForEach(servers) { server in
        switch server.status {
        case .connecting:
          line("Connecting to \(server.name)…", "bolt.horizontal")
        case .offline(let reason):
          line(
            "\(server.name) is not connected, so \(limits ? "its limits are" : "the totals leave it") out.", "wifi.slash", detail: reason)
        case .online:
          // With no machine answering, the page's own failed state carries the reason.
          if !limits, answered, let error = store.reading(server)?.error {
            HStack(alignment: .firstTextBaseline) {
              line("\(server.name): \(error)", "exclamationmark.triangle")
              Button("Try Again") { Task { await store.load(server) } }.controlSize(.small)
            }
          } else if !limits, answered, let reading = store.reading(server), reading.loading, reading.summary == nil {
            line("Totals are partial while \(server.name) is still scanning.", "hourglass")
          }
        }
      }
      ForEach(merged.mismatches, id: \.environmentId) { line($0.text, "exclamationmark.triangle") }
      if !limits {
        ForEach(messages, id: \.self) { line($0, "exclamationmark.circle") }
        if !merged.duplicates.isEmpty {
          // The folders are long paths, so they stay folded until asked for.
          DisclosureGroup {
            Text(merged.duplicates.joined(separator: "\n")).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
          } label: {
            line("Counted once across machines sharing a transcript folder", "square.on.square")
          }
          .foregroundStyle(.secondary)
        }
      }
    }
    .font(.callout)
  }

  private var messages: [String] {
    store.usage(servers).flatMap { environment in
      Format.sourceMessages(environment.summary.sources).map { servers.count > 1 ? "\(environment.label): \($0)" : $0 }
    }
  }

  private func line(_ text: String, _ symbol: String, detail: String? = nil) -> some View {
    Label {
      Text(text).textSelection(.enabled)
    } icon: {
      Image(systemName: symbol)
    }
    .foregroundStyle(.secondary).help(detail ?? "")
  }
}
