import O2Core
import SwiftUI
import T3Kit

/// Every provider and account, and the page of the one that was opened.
struct AgentsPane: View {
  var body: some View {
    Frame { server in
      if let id = Store.shared.selected, let row = Store.shared.row(id, of: server) {
        AgentDetail(server: server, row: row).id(Store.shared.key(server, id))
      } else {
        AgentList(server: server)
      }
    }
  }
}

private struct AgentList: View {
  let server: Server
  private var store: Store { .shared }

  var body: some View {
    let settings = store.settings(of: server)
    Form {
      Section("Agents") {
        ForEach(store.rows(of: server)) { row in
          AgentRow(server: server, row: row, provider: store.provider(row.id, of: server))
        }
      }
      Section {
        Updates(server: server, settings: settings)
      }
      Section {
        HStack {
          Button("Add Agent…", systemImage: "plus") { store.sheet = .addAgent }
          Spacer()
          Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refresh(server) } }
            .help("Check every agent again")
        }
        .disabled(server.status != .online)
      }
    }
    .formStyle(.grouped).scrollContentBackground(.hidden)
  }
}

private struct Updates: View {
  let server: Server
  let settings: JSON

  var body: some View {
    toggle(
      "enableProviderUpdateChecks", standard: true, title: "Check for agent updates",
      note: "Looks for newer versions of the agents' programs.")
    toggle(
      "autoUpdateProviders", standard: false, title: "Update agents automatically",
      note: "Installs updates where T3 Code can, when no thread is working.")
  }

  private func toggle(_ key: String, standard: Bool, title: String, note: String) -> some View {
    let locked = Store.shared.locked(key, on: server)
    return Toggle(isOn: Binding(
      get: { settings[key]?.bool ?? standard },
      set: { on in Task { await Store.shared.update(server) { _ in .init(patch: [key: .bool(on)]) } } })
    ) {
      Titled(title, locked.map { "Managed by \($0)." } ?? note)
    }
    .toggleStyle(.switch).disabled(locked != nil || server.status != .online)
  }
}

private struct AgentRow: View {
  let server: Server
  let row: Row
  let provider: Provider?

  var body: some View {
    let enabled = Instances.isEnabled(row.instance)
    let summary = enabled ? Status.summary(provider.map(shownOn)) : Summary(headline: "Off")
    let tone = Status.tone(provider.map(shownOn), enabled: enabled)
    HStack(spacing: 10) {
      Button {
        Store.shared.selected = row.id
      } label: {
        HStack(spacing: 10) {
          AgentIcon(driver: row.driver, size: 24)
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(row.name)
              if provider?.installed == true, let version = Status.versionLabel(provider?.version) {
                Text(version).foregroundStyle(.secondary).monospacedDigit()
              }
              if let badge = provider?.badge ?? Driver.named(row.driver)?.badge {
                Text(badge).font(.caption).foregroundStyle(.secondary)
              }
              if enabled, let provider, Status.advisory(provider) != nil {
                Image(systemName: "arrow.up.circle").foregroundStyle(.secondary).help("Update available")
                  .accessibilityLabel("Update available")
              }
            }
            HStack(spacing: 4) {
              Image(systemName: tone.symbol).foregroundStyle(tone.color).imageScale(.small).accessibilityHidden(true)
              Text(summary.headline).foregroundStyle(.secondary).font(.callout).lineLimit(1)
            }
          }
          Spacer(minLength: 8)
          Image(systemName: "chevron.forward").foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      EnableSwitch(server: server, row: row).labelsHidden()
    }
  }

  /// The provider as the settings have it, so a switch just flipped reads right before the check does.
  private func shownOn(_ provider: Provider) -> Provider {
    Provider(provider.json.with("enabled", true))
  }
}

/// Turns a provider on and off.
struct EnableSwitch: View {
  let server: Server
  let row: Row
  var title = "Enabled"
  var note: String?

  var body: some View {
    let locked = Store.shared.locked("providerInstances.\(row.id)", on: server)
    Toggle(isOn: Binding(
      get: { Instances.isEnabled(row.instance) },
      set: { on in Task { _ = await Store.shared.change(server, row.id) { Instances.setting($0, enabled: on) } } })
    ) {
      Titled(title, locked.map { "Managed by \($0)." } ?? note)
    }
    .toggleStyle(.switch)
    .disabled(locked != nil || row.driver == "grok" || server.status != .online)
    .accessibilityLabel("Use \(row.name)")
  }
}
