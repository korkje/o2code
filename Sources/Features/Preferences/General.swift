import O2Core
import SwiftUI
import T3Kit

extension [Server] {
  var targets: [Target] { map { Target(server: $0) } }
}

/// How the servers behave as a whole, and the window around them.
struct GeneralPane: View {
  var body: some View {
    Pane { servers in
      let targets = servers.targets
      Page {
        Section("Agents") {
          Flag(
            path: "continueThreadsAfterServerUpdate", title: "Continue threads after restarts",
            note: "Resume interrupted threads after an update, crash or machine restart.", targets: targets)
          Flag(
            path: "keepAwakeWhileAgentsWork", title: "Keep awake while agents work",
            note: "Stops the computer from sleeping while agents are working. Closing a laptop lid still puts it to sleep.", targets: targets)
          BackgroundActivity(targets: targets)
        }
        .jumpSection("agents")
        Section("New Projects") {
          Line(
            path: "addProjectBaseDirectory", title: "Add project starts in",
            note: "Leave empty to use “~/” when Add Project opens its folder list.", prompt: "~/", targets: targets)
          Flag(
            path: "ghqCloneLayout", title: "Clone into host folders",
            note: "Clones go to github.com/owner/repo under the folder above, like ghq.", targets: targets)
        }
        .jumpSection("new-projects")
        Section("Privacy") {
          Telemetry(servers: servers)
          Choice(
            path: "agentFeedback.mode", title: "Agent feedback",
            note: "Whether agents send short reports about T3 Code to the T3 team.", targets: targets,
            options: [("Off", "off"), ("When I Ask", "on-request"), ("Automatic", "auto")])
        }
        .jumpSection("privacy")
        Section { SidebarRows() } header: { Text("Sidebar") } footer: { Text("Kept on this Mac.") }.jumpSection("sidebar")
        Section { UsageRows() } header: { Text("Usage Limits") } footer: { Text("Kept on this Mac.") }.jumpSection("usage-limits")
        Section { ConfirmationRows() } header: { Text("Ask Before") } footer: { Text("Kept on this Mac.") }.jumpSection("confirmations")
        Section { RestoreDefaults() }.jumpSection("restore")
      }
    }
  }
}

private struct BackgroundActivity: View {
  let targets: [Target]

  var body: some View {
    Setting(
      path: "backgroundActivity", title: "Background activity",
      note: "How much the machine does on its own, such as fetching from Git and checking on agents.", targets: targets
    ) { value, set in
      let profile = value.map { $0["profile"]?.string ?? "balanced" }
      Picker("Background activity", selection: Binding<String?>(
        get: { profile }, set: { if let new = $0 { set(["schemaVersion": 1, "profile": .string(new), "overrides": [:]]) } })
      ) {
        if value == nil { Text("Mixed").tag(String?.none) }
        Text("Balanced").tag(String?.some("balanced"))
        Text("Performance").tag(String?.some("performance"))
        Text("Battery Saver").tag(String?.some("battery-saver"))
        // Intervals set one by one in T3 Code are kept until a profile is chosen here.
        if profile == "custom" { Text("Custom").tag(String?.some("custom")) }
      }
      .labelsHidden().fixedSize()
    }
  }
}

/// Changed with a call of its own, not with the other settings.
private struct Telemetry: View {
  let servers: [Server]

  private var store: Store { .shared }

  var body: some View {
    let tiers = servers.map { server in
      let seen = store.configs[server.id]?["observability"]?["telemetry"]?["configuredTier"]
      return seen ?? store.settings(of: server)["telemetryTier"] ?? .null
    }
    let common = Rules.common(tiers)?.string
    Picker(selection: Binding<String?>(
      get: { common }, set: { tier in
        guard let tier else { return }
        Task {
          for server in servers where server.status == .online {
            if await store.call(server, "server.setTelemetryTier", ["tier": .string(tier)]) != nil { await refresh(server) }
          }
        }
      })
    ) {
      if common == nil { Text(Rules.common(tiers) == nil ? "Mixed" : "Unknown").tag(String?.none) }
      Text("Off").tag(String?.some("off"))
      Text("Minimal").tag(String?.some("minimal"))
      Text("Full").tag(String?.some("full"))
    } label: {
      Text("Telemetry")
      Text(Self.notes[common ?? ""] ?? (Rules.common(tiers) == nil ? "Differs between machines." : "Not reported by this machine."))
    }
    .id("telemetryTier")
    .disabled(!servers.contains { $0.status == .online })
  }

  private static let notes = [
    "off": "Sends no usage data, error reports or diagnostics.",
    "minimal": "Sends basic usage data, such as the providers and models you use.",
    "full": "Also sends error reports, performance data and custom model names.",
  ]

  private func refresh(_ server: Server) async {
    if let config = await store.call(server, "server.getConfig") { store.keep(config: config, of: server) }
  }
}
