import AppKit
import O2Core
import SwiftUI
import T3Kit

/// What T3 says about space on disk (DatabaseStorageNotice.tsx, StorageSettings.tsx).
enum Space {
  static func bytes(_ count: Double) -> String { count < 1 ? "0 bytes" : ByteCountFormatStyle(style: .binary).format(Int64(count)) }

  /// How long a rebuild keeps the server offline, at about two gigabytes a minute.
  static func minutes(liveBytes: Double) -> Int { max(1, Int((liveBytes / Double(1 << 30) / 2).rounded(.up))) }

  static func counts(_ report: JSON) -> String {
    let count = { (name: String) in report["counts"]?[name]?.int ?? 0 }
    let failed = count("failed")
    return "\(count("removed")) removed, \(count("kept")) kept" + (failed > 0 ? ", \(failed) failed" : "")
  }

  static func summary(_ report: JSON) -> String {
    let failed = report["counts"]?["failed"]?.int ?? 0
    let recovered = "\(bytes(report["bytesFreed"]?.number ?? 0)) recovered."
    return failed > 0 ? "\(recovered) \(failed) item\(failed == 1 ? "" : "s") couldn’t be removed." : recovered
  }

  static func name(_ entry: JSON) -> String {
    switch entry["kind"]?.string {
    case "logs": "Rotated logs"
    case "browser-artifacts": "Browser artifacts"
    default:
      entry["threadTitle"]?.string ?? entry["path"]?.string.map { String($0.split(separator: "/").last ?? "Worktree") } ?? "Worktree"
    }
  }

  /// Whether any cleanup rule would remove something.
  static func isCleaning(_ settings: JSON) -> Bool {
    let rules = Rules.cleanup(settings)
    let storage = Rules.value("storageCleanup", in: settings)
    return ["worktreeAfterDays", "worktreeSettledAfterDays"].contains { rules[$0]?.int != nil }
      || ["worktreeOnMerge", "worktreeOnDelete", "worktreeUnchanged"].contains { rules[$0]?.bool == true }
      || ["browserArtifactsAfterDays", "logsAfterDays"].contains { storage[$0]?.int != nil }
      || Rules.value("projectSettingsOverrides", in: settings).object?.values.contains { $0["worktreeCleanup"]?["mode"]?.string == "custom" } == true
  }
}

/// Worktrees, the database and logs: what takes space and what is cleaned up.
struct StoragePane: View {
  var body: some View {
    Pane { servers in
      let targets = servers.targets
      Page {
        Section {
          Flag(path: "storageCleanup.worktreeOnDelete", title: "Delete worktrees with deleted threads", note: "Worktrees with local changes are kept.", targets: targets)
          Flag(path: "storageCleanup.worktreeOnMerge", title: "Delete merged worktrees", note: "Merged pull requests whose commits are in the default branch.", targets: targets)
          Days(path: "storageCleanup.worktreeAfterDays", title: "Delete inactive worktrees", note: "After their threads have been quiet this long.", targets: targets)
          if servers.contains(where: { Store.shared.supports("settledWorktreeCleanup", $0) }) {
            Days(path: "storageCleanup.worktreeSettledAfterDays", title: "Delete settled worktrees", note: "This long after the thread settles. 0 removes them at the next cleanup.", targets: targets, range: 0...3650)
          }
          Flag(path: "storageCleanup.worktreeUnchanged", title: "Delete unchanged worktrees", note: "Those with no commits beyond the default branch.", targets: targets)
          Choice(
            path: "storageCleanup.worktreeKeepWhen", title: "Keep worktrees with local changes", targets: targets,
            options: [("Any local files", "any-local-files"), ("Uncommitted changes", "uncommitted-changes"), ("Edited tracked files", "tracked-changes")])
        } header: {
          Text("Worktree Cleanup")
        } footer: {
          Text("Branches and thread history are kept. A project can have rules of its own, under Projects.")
        }
        .jumpSection("cleanup")
        Section("Artifacts, Logs and History") {
          Days(path: "storageCleanup.browserArtifactsAfterDays", title: "Delete old browser artifacts", note: "Older capture links stop working.", targets: targets)
          Days(path: "storageCleanup.logsAfterDays", title: "Delete old rotated logs", note: "Current logs are kept.", targets: targets)
          if servers.contains(where: { Store.shared.supports("deleteOldToolCalls", $0) }) {
            Flag(
              path: "deleteOldToolCalls", title: "Delete old tool calls (beta)",
              note: "Removes tool calls and reasoning from idle threads once the database is over 1 GiB. Messages and answers stay.", targets: targets)
          }
        }
        .jumpSection("artifacts")
        ForEach(servers) { ServerStorage(server: $0, isNamed: servers.count > 1) }
      }
    }
  }
}

private struct ServerStorage: View {
  let server: Server
  let isNamed: Bool
  @State private var database: JSON?
  @State private var report: JSON?
  @State private var reportFailure: String?
  @State private var resources: JSON?
  @State private var isCleaning = false
  @State private var isReclaiming = false
  @State private var asks = false

  private var store: Store { .shared }

  var body: some View {
    let worktrees = Set(server.shell.threads.values.compactMap(\.worktree)).count
    Section(isNamed ? "On \(server.name)" : "Space") {
      LabeledContent("Worktrees used by threads", value: "\(worktrees)")
        .task(id: server.connection.map(ObjectIdentifier.init)) { await load() }
      if let free = resources?["diskFreeBytes"]?.number, let total = resources?["diskTotalBytes"]?.number {
        LabeledContent("Free disk space", value: "\(Space.bytes(free)) of \(Space.bytes(total))")
      }
      if let database { rows(database) }
      lastRun
    }
    .jumpSection("space")
    .disabled(server.status != .online)
  }

  @ViewBuilder private func rows(_ database: JSON) -> some View {
    let size = database["databaseBytes"]?.number ?? 0
    let free = database["reclaimableBytes"]?.number ?? 0
    LabeledContent("Database size", value: Space.bytes(size))
    if free >= Double(1 << 30) {
      let canReclaim = database["incrementalVacuumEnabled"]?.bool == true ? database["canReclaimIncremental"]?.bool : database["canReclaim"]?.bool
      LabeledContent {
        if canReclaim == true {
          Button("Reclaim…") { asks = true }.disabled(isReclaiming)
        } else if let command = database["compactCommand"]?.string {
          Button("Copy Command") {
            Outside.copy(command)
          }
          .help(command)
        }
      } label: {
        Text("Reclaim freed database space")
        Text("\(Space.bytes(free)) is still held after history cleanup.")
        if let failure = database["reclaimFailure"]?.string { Text("The last attempt failed: \(failure)") }
      }
      .confirmationDialog("Reclaim \(Space.bytes(free)) on \(server.name)?", isPresented: $asks) {
        Button("Restart and Reclaim", role: .destructive) {
          isReclaiming = true
          Task {
            _ = await store.call(server, "server.reclaimDatabaseSpace")
            isReclaiming = false
          }
        }
      } message: {
        Text("T3 Code on \(server.name) stops, rebuilds its database and starts again. It is offline for about \(Space.minutes(liveBytes: size - free)) min. Running agents stop.")
      }
    }
  }

  @ViewBuilder private var lastRun: some View {
    let isOn = Space.isCleaning(store.settings(of: server))
    LabeledContent {
      if isCleaning { ProgressView().controlSize(.small) }
      Button("Delete Now") { Task { await clean() } }.disabled(!isOn || isCleaning)
    } label: {
      Text("Cleanup")
      if !isOn {
        Text("Turn on a cleanup rule to use this.")
      } else if let reportFailure {
        Text("Could not load the last run. \(reportFailure)")
      } else if let report, !report.isNull {
        let when = report["finishedAt"]?.date.map { "Last run \($0.formatted(.relative(presentation: .named))). " } ?? ""
        Text(when + Space.summary(report))
      } else {
        Text("Cleanup hasn’t run yet.")
      }
    }
    .id("storageCleanup")
    if let report, !report.isNull {
      let entries = report["entries"]?.array ?? []
      DisclosureGroup("Last run: \(Space.counts(report))") {
        if entries.isEmpty { Text("Nothing needed cleanup.") }
        ForEach(Array(entries.prefix(50).enumerated()), id: \.offset) { _, entry in
          LabeledContent {
            Text(entry["outcome"]?.string?.capitalized ?? "")
          } label: {
            Text(Space.name(entry))
            if let reason = entry["reason"]?.string { Text(reason) }
          }
        }
        let more = (report["omittedCount"]?.int ?? 0) + max(0, entries.count - 50)
        if more > 0 { Text("\(more) more results.") }
      }
    }
  }

  private func load() async {
    guard server.status == .online, let connection = server.connection else { return }
    resources = try? await connection.call("server.getHostResources", [:], limit: .seconds(30))
    database = try? await Failures.first("server.getDatabaseStorage", over: connection)
    if database?.isNull == true { database = nil }
    do {
      (report, reportFailure) = (try await Failures.first("server.getStorageCleanupReport", over: connection), nil)
    } catch {
      reportFailure = Failures.describe(error)
    }
  }

  private func clean() async {
    isCleaning = true
    if let result = await store.call(server, "server.runStorageCleanup") { report = result }
    isCleaning = false
  }
}
