import O2Core
import SwiftUI

/// What an empty tab shows: the servers running on the thread's machine, and pages opened before.
struct StartPage: View {
  let tab: Tab
  @Environment(AppModel.self) private var model
  @State private var local = LocalServers()
  @State private var attempt = 0

  var body: some View {
    let recent = Array((History.shared.projects[tab.project] ?? []).prefix(8))
    let isOnline = tab.server?.status == .online
    Group {
      if recent.isEmpty, local.servers?.isEmpty != false, local.failure == nil, isOnline {
        if local.servers == nil {
          ProgressView("Looking for local servers").controlSize(.small)
        } else {
          ContentUnavailableView(
            "No Preview Yet", systemImage: "globe",
            description: Text("Type an address above, or run a dev script. Local servers this thread starts show up here."))
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            // T3's order: what was used, then what is running.
            if !recent.isEmpty { history(recent) }
            servers(isOnline: isOnline)
          }
          .padding(14)
          .frame(maxWidth: 560)
          .frame(maxWidth: .infinity)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task(id: "\(tab.project) \(isOnline) \(attempt)") {
      guard let server = tab.server, isOnline else { return }
      await local.follow(server, projectId: tab.project.split(separator: " ").last.map(String.init))
    }
  }

  @ViewBuilder private func servers(isOnline: Bool) -> some View {
    if !isOnline {
      section("Local servers") {
        Label("\(tab.server?.name ?? "The machine") is offline. Its servers show when it is back.", systemImage: "wifi.slash")
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    } else if let failure = local.failure {
      section("Local servers") {
        Text("They couldn’t be listed. \(failure)").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Button("Try Again") { attempt += 1 }
      }
    } else if let found = local.servers, !found.isEmpty {
      section("Local servers") {
        ForEach(found) { server in
          row(server.processName ?? "Listening", "\(server.host):\(String(server.port))", "server.rack") {
            if let url = try? Address.normalize(server.url) { tab.open(url) }
          }
        }
        Text("Select a live local server to open it in this tab.").font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private func history(_ visits: [Visit]) -> some View {
    section("Recently used") {
      ForEach(visits) { visit in
        let url = WebURL(visit.url)
        let address = url.map { $0.host + ($0.path == "/" ? "" : $0.path) + ($0.query.map { "?" + $0 } ?? "") } ?? visit.url
        row(visit.title ?? address, "\(visit.title == nil ? "" : address + " · ")\(visit.at.formatted(.relative(presentation: .named)))", "clock") {
          tab.open(visit.url)
        }
        .contextMenu {
          Button("Open in Default Browser") { Actions.openExternally(visit.url, on: tab.server) { tab.notice = $0 } }
          Button("Remove") { History.shared.remove(visit.url, project: tab.project) }
        }
        .accessibilityAction(named: "Remove") { History.shared.remove(visit.url, project: tab.project) }
      }
    }
  }

  private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.headline).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func row(_ title: String, _ detail: String, _ symbol: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
        VStack(alignment: .leading, spacing: 1) {
          Text(title).lineLimit(1)
          Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10).padding(.vertical, 7)
      .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }
}
