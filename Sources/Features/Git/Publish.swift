import O2Core
import SwiftUI
import T3Kit

/// The hosts a repository can be published to, and what goes in the request.
struct PublishHost: Identifiable, Equatable {
  struct Kind {
    var id: String
    var label: String
    /// Where the repository lands. Nil when it depends on the server's setup.
    var address: String?
    var pathHint: String
  }

  static let kinds = [
    Kind(id: "github", label: "GitHub", address: "github.com", pathHint: "owner/repo"),
    Kind(id: "gitlab", label: "GitLab", address: nil, pathHint: "group/project"),
    Kind(id: "bitbucket", label: "Bitbucket", address: "bitbucket.org", pathHint: "workspace/repository"),
    Kind(id: "azure-devops", label: "Azure DevOps", address: "dev.azure.com", pathHint: "project/repository"),
  ]

  var id: String
  var label: String
  var address: String?
  var pathHint: String
  var account: String?
  /// Why it can't be used yet. Nil when it can.
  var hint: String?

  var isReady: Bool { hint == nil }

  /// From `server.discoverSourceControl`, ready ones first.
  static func all(_ discovery: JSON) -> [PublishHost] {
    let found = discovery["sourceControlProviders"]?.array ?? []
    let hosts = kinds.map { kind in
      var host = PublishHost(id: kind.id, label: kind.label, address: kind.address, pathHint: kind.pathHint)
      guard let item = found.first(where: { $0["kind"]?.string == kind.id }) else {
        host.hint = "Its status is unavailable. Rescan source control in T3 Code’s settings."
        return host
      }
      let auth = item["auth"]
      host.account = some(auth?["account"])
      host.address = kind.address ?? some(auth?["host"])
      if item["status"]?.string != "available" {
        host.hint = item["installHint"]?.string ?? "\(kind.label) isn’t set up on the server."
      } else if auth?["status"]?.string == "unauthenticated" {
        host.hint = some(auth?["detail"]) ?? "\(kind.label) is not signed in. Set it up in T3 Code’s settings."
      }
      return host
    }
    return hosts.filter(\.isReady) + hosts.filter { !$0.isReady }
  }

  /// The wire spells an optional value `{_tag: "Some", value}`.
  private static func some(_ option: JSON?) -> String? { option?["value"]?.string }

  /// A repository needs both an owner and a name.
  static func isComplete(_ repository: String) -> Bool {
    let parts = repository.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: false)
      .map { $0.trimmingCharacters(in: .whitespaces) }
    return parts.count > 1 && !parts[0].isEmpty && !parts.dropFirst().joined(separator: "/").isEmpty
  }

  static func request(
    folder: String, host: PublishHost, address: String?, repository: String, isPublic: Bool, remote: String, usesHTTPS: Bool
  ) -> JSON {
    let name = remote.trimmingCharacters(in: .whitespaces)
    var request: [String: JSON] = [
      "cwd": .string(folder), "provider": .string(host.id), "repository": .string(repository.trimmingCharacters(in: .whitespaces)),
      "visibility": isPublic ? "public" : "private", "remoteName": .string(name.isEmpty ? "origin" : name),
      "protocol": usesHTTPS ? "https" : "ssh",
    ]
    // Only a host the server chose is sent back, so it can refuse if that has changed.
    if kinds.first(where: { $0.id == host.id })?.address == nil, let address { request["expectedHost"] = .string(address) }
    return .object(request)
  }
}

struct PublishSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let place: Place

  @State private var hosts: [PublishHost]?
  @State private var problem: String?
  @State private var hostId = ""
  @State private var repository = ""
  @State private var isPublic = false
  @State private var remote = "origin"
  @State private var usesHTTPS = false
  /// The address a host without a fixed one would publish to.
  @State private var address: String?
  @State private var isPublishing = false
  @State private var failure: String?
  @State private var published: (title: String, detail: String)?

  private var host: PublishHost? { hosts?.first { $0.id == hostId } }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Publish Repository").font(.title3.weight(.semibold))
        Text("Pick where to host it, then point us at a repo to push to.").foregroundStyle(.secondary)
      }
      .padding([.horizontal, .top], 20).padding(.bottom, 4)
      if let published {
        ContentUnavailableView(published.title, systemImage: "checkmark.circle", description: Text(published.detail))
      } else if let hosts {
        form(hosts)
      } else if let problem {
        ContentUnavailableView("Couldn’t Check Source Control", systemImage: "exclamationmark.triangle", description: Text(problem))
      } else {
        ProgressView("Checking source control…").controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      Divider()
      HStack {
        if isPublishing {
          ProgressView().controlSize(.small)
          Text("Publishing to \(host?.label ?? "the host")…").foregroundStyle(.secondary)
        }
        Spacer()
        if published == nil {
          Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
          Button("Publish") { Task { await publish() } }.keyboardShortcut(.defaultAction).disabled(!canPublish)
        } else {
          Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
      }
      .padding(16)
    }
    .frame(width: 480, height: 520)
    .task { await discover() }
    .task(id: hostId) { await findAddress() }
  }

  private var canPublish: Bool { host?.isReady == true && PublishHost.isComplete(repository) && !isPublishing }

  private func form(_ hosts: [PublishHost]) -> some View {
    Form {
      Section {
        Picker("Host", selection: $hostId) {
          ForEach(hosts) { Text($0.isReady ? $0.label : "\($0.label) (setup required)").tag($0.id) }
        }
        if let hint = host?.hint { Text(hint).foregroundStyle(.secondary).textSelection(.enabled) }
      }
      Section {
        TextField("Repository", text: $repository, prompt: Text(host?.pathHint ?? "owner/repo")).autocorrectionDisabled()
        if let address { LabeledContent("Publishes to") { Text(address) } }
        Picker("Visibility", selection: $isPublic) {
          Text("Private: only invited people").tag(false)
          Text("Public: anyone on the web").tag(true)
        }
        .pickerStyle(.radioGroup)
      }
      Section("Advanced") {
        TextField("Remote", text: $remote, prompt: Text("origin")).autocorrectionDisabled()
        Picker("Protocol", selection: $usesHTTPS) {
          Text("SSH").tag(false)
          Text("HTTPS").tag(true)
        }
        .pickerStyle(.segmented)
      }
      if let failure {
        Section {
          Label("Publish failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
          Text(failure).textSelection(.enabled)
          Button("Copy") { Clipboard.copy(failure) }
        }
      }
    }
    .formStyle(.grouped)
    .disabled(isPublishing)
    // Changing host starts from that host's account.
    .onChange(of: hostId) { repository = host?.account.map { "\($0)/" } ?? "" }
  }

  private func discover() async {
    if let made = GitCenter.shared.madeUpDiscovery {
      show(PublishHost.all(made))
    } else if let connection = model.server(place.checkout.server)?.connection {
      do {
        show(PublishHost.all(try await connection.call("server.discoverSourceControl")))
      } catch {
        problem = Failures.describe(error)
      }
    } else {
      problem = "Not connected."
    }
  }

  private func show(_ found: [PublishHost]) {
    hosts = found
    hostId = found.first?.id ?? ""
    repository = found.first?.account.map { "\($0)/" } ?? ""
  }

  private func findAddress() async {
    address = host?.address
    guard address == nil, let host, let connection = model.server(place.checkout.server)?.connection else { return }
    let found = try? await connection.call("sourceControl.publishHost", ["cwd": .string(place.folder), "provider": .string(host.id)])
    if !Task.isCancelled { address = found?["host"]?.string }
  }

  private func publish() async {
    guard let host, let connection = model.server(place.checkout.server)?.connection else { return }
    (isPublishing, failure) = (true, nil)
    defer { isPublishing = false }
    let request = PublishHost.request(
      folder: place.folder, host: host, address: address, repository: repository, isPublic: isPublic, remote: remote, usesHTTPS: usesHTTPS)
    do {
      let result = try await connection.call("sourceControl.publishRepository", request)
      let branch = result["branch"]?.string ?? "The branch"
      published = result["status"]?.string == "pushed"
        ? ("Repository Published", "\(branch) is now live on \(host.label).")
        : ("Repository Created", "Remote “\(result["remoteName"]?.string ?? remote)” is set up. Make a commit and push it to share your code.")
      GitCenter.shared.refresh(at: place, model: model)
    } catch {
      failure = Failures.describe(error)
    }
  }
}
