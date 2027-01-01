import O2Core
import SwiftUI
import T3Kit

/// Shown until the first server is connected.
struct WelcomeView: View {
  var body: some View {
    VStack(spacing: 24) {
      Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
      Text("Connect to T3 Code").font(.largeTitle.weight(.semibold))
      ConnectForm()
    }
    .frame(maxWidth: 460)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(40)
  }
}

struct MachinesPane: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    Form {
      Section("Machines") {
        ForEach(model.servers) { ServerRow(server: $0) }
      }
      Section { ConnectForm() } header: { Text("Add a Machine") }
    }
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
  }
}

private struct ServerRow: View {
  @Environment(AppModel.self) private var model
  let server: Server
  @State private var isRemoving = false
  @State private var isRenaming = false
  @State private var name = ""

  var body: some View {
    LabeledContent {
      HStack {
        Button("Rename…") { (name, isRenaming) = (server.name, true) }
        Button("Remove…") { isRemoving = true }
      }
    } label: {
      Label {
        VStack(alignment: .leading, spacing: 2) {
          Text(server.name)
          Text(detail).font(.callout).foregroundStyle(.secondary)
          if server.status == .online, let version = server.version, T3Version.isNewer(version) {
            Text("Runs T3 Code \(version). O2 Code is tested with \(T3Version.tested), so something new may be missing.")
              .font(.callout).foregroundStyle(.secondary)
          } else if server.status == .online, let version = server.version, T3Version.isOlder(version) {
            Text("Runs T3 Code \(version), and O2 Code is made for \(T3Version.tested). Update T3 Code there if something does not work.")
              .font(.callout).foregroundStyle(.secondary)
          }
        }
      } icon: {
        Image(systemName: "desktopcomputer").foregroundStyle(server.status == .online ? .green : .secondary)
      }
    }
    .alert("Rename \(server.name)", isPresented: $isRenaming) {
      TextField("Name", text: $name, prompt: Text(server.ownName))
      Button("Rename") { model.rename(server, to: name) }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Only O2 Code on this Mac uses this name. Leave it empty to use the machine’s own.")
    }
    .confirmationDialog("Remove \(server.name)?", isPresented: $isRemoving) {
      Button("Remove", role: .destructive) { model.remove(server) }
    } message: {
      Text("Its threads and projects stay as they are. You can add it again with a new link.")
    }
  }

  private var detail: String {
    switch server.status {
    case .online: server.isThisMac ? "This Mac" : server.address
    case .connecting: "Connecting…"
    case .offline(let reason): reason
    }
  }
}

/// One click for this Mac, a link for any other machine.
private struct ConnectForm: View {
  @Environment(AppModel.self) private var model
  @State private var link = ""
  @State private var error: String?
  @State private var isConnecting = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if LocalT3.isInstalled, model.localServer == nil {
        VStack(alignment: .leading, spacing: 6) {
          Button("Connect This Mac", systemImage: "desktopcomputer") { connect { try await model.connectThisMac() } }
            .buttonStyle(.borderedProminent)
          Text("T3 Code must be running.").font(.callout).foregroundStyle(.secondary)
        }
        Divider()
      }
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          TextField("Link", text: $link, prompt: Text("http://…/pair#token=…"))
            .textFieldStyle(.roundedBorder).labelsHidden().onSubmit(connectLink)
          Button("Connect", action: connectLink).disabled(link.isEmpty)
        }
        Text("For another machine, create a link there: in T3 Code under Settings → Sharing & access, or with t3 pair in a terminal.")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if isConnecting { ProgressView().controlSize(.small) }
      if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
    }
    .controlSize(.large)
    .disabled(isConnecting)
  }

  private func connectLink() {
    guard !link.isEmpty else { return }
    connect {
      try await model.pair(link: link)
      link = ""
    }
  }

  private func connect(_ action: @escaping () async throws -> Void) {
    guard !isConnecting else { return }
    isConnecting = true
    error = nil
    Task {
      do { try await action() } catch { self.error = error.localizedDescription }
      isConnecting = false
    }
  }
}
