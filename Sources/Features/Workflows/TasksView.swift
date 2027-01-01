import O2Core
import SwiftUI
import T3Kit

/// Scheduled tasks, with what each did last and what it does next.
struct TasksView: View {
  @Environment(AppModel.self) private var model
  @Bindable private var state = PageState.shared

  private var servers: [Server] {
    state.allServers || model.servers.count == 1 ? model.servers : state.server(model).map { [$0] } ?? []
  }

  var body: some View {
    let servers = servers
    let feeds = servers.map { Automations.shared.feed($0.id) }
    let tasks = feeds.flatMap(\.tasks)
    if tasks.isEmpty, feeds.allSatisfy({ $0.schedules == .ready }), servers.allSatisfy({ $0.status == .online }) {
      NoTasks(server: state.server(model))
    } else {
      List {
        ForEach(servers) { server in
          let feed = Automations.shared.feed(server.id)
          SwiftUI.Section {
            status(server, feed)
            ForEach(feed.tasks) { task in TaskRow(server: server, feed: feed, task: task) }
          } header: {
            if model.servers.count > 1 { Text(server.name) }
          }
        }
      }
      .listStyle(.inset)
    }
  }

  @ViewBuilder private func status(_ server: Server, _ feed: Feed) -> some View {
    if server.status != .online {
      Label(
        feed.tasks.isEmpty ? "Not connected. Its tasks show when it reconnects." : "Not connected. Showing what was last known.",
        systemImage: "wifi.slash"
      ).foregroundStyle(.secondary)
    } else {
      switch feed.schedules {
      case .loading: ProgressView("Loading scheduled tasks…").controlSize(.small)
      case .unsupported: Label("Scheduled tasks need a newer T3 Code on this server.", systemImage: "arrow.down.circle").foregroundStyle(.secondary)
      case .failed(let message):
        HStack {
          Label("Could not load scheduled tasks. \(message)", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
          Spacer()
          Button("Try Again") { feed.retry(server) }
        }
      case .ready where feed.tasks.isEmpty: Text("No scheduled tasks.").foregroundStyle(.secondary)
      default: EmptyView()
      }
    }
  }
}

private struct NoTasks: View {
  @Environment(AppModel.self) private var model
  let server: Server?

  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        ContentUnavailableView(
          "No Scheduled Tasks Yet", systemImage: "clock.arrow.circlepath",
          description: Text(
            "A task runs a prompt on a schedule, in a project checkout or a new worktree, and shows up in the sidebar as a thread when it runs.")
        )
        .fixedSize(horizontal: false, vertical: true)
        Button("New Task") { if let server { PageState.shared.edit(nil, on: server, model: model) } }.buttonStyle(.borderedProminent)
        VStack(alignment: .leading, spacing: 0) {
          Text("Start from a template").font(.headline).padding(.bottom, 6)
          ForEach(ScheduleTemplate.all) { template in
            Divider()
            Button {
              if let server { PageState.shared.edit(nil, on: server, model: model, template: template) }
            } label: {
              VStack(alignment: .leading, spacing: 2) {
                Text(template.title).fontWeight(.medium)
                Text("\(template.cadence) · \(template.prompt)").font(.callout).foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8).contentShape(.rect)
            }
            .buttonStyle(.plain)
          }
          Divider()
          Text("How a run works").font(.headline).padding(.top, 18).padding(.bottom, 6)
          Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            explain("On schedule", "The task starts at its time as long as the server is running.")
            explain("In its workspace", "A project checkout or a fresh worktree, with the model you chose.")
            explain("As a thread", "It lands in the sidebar as a thread, like any other run.")
          }
          .font(.callout)
        }
        .frame(maxWidth: 460)
        .disabled(server?.status != .online)
      }
      .padding(24)
      .frame(maxWidth: .infinity)
    }
  }

  private func explain(_ name: String, _ text: String) -> some View {
    GridRow {
      Text(name).fontWeight(.medium)
      Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }
}

private struct TaskRow: View {
  @Environment(AppModel.self) private var model
  let server: Server
  let feed: Feed
  let task: ScheduledTask

  private var isOnline: Bool { server.status == .online }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          Text(task.title).fontWeight(.medium).lineLimit(1)
          if let status = ScheduleWords.status(task.status) {
            Label(status, systemImage: task.status == "failed" ? "xmark.circle.fill" : task.status == "succeeded" ? "checkmark.circle" : "circle.dotted.circle")
              .font(.caption).labelStyle(.titleAndIcon)
              .foregroundStyle(task.status == "failed" ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
          }
        }
        TimelineView(.periodic(from: .now, by: 30)) { context in
          Text(ScheduleWords.line(task, timeZone: feed.timeZone, now: context.date)).font(.callout).foregroundStyle(.secondary)
        }
        if !task.prompt.isEmpty {
          Text(task.prompt.split(whereSeparator: \.isNewline).joined(separator: " ")).font(.callout).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.tail).help(task.prompt)
        }
        links
        if let error = task.lastRunError {
          Text(task.lastRunAt == nil ? error : "\(Wording.ago(task.lastRunAt)): \(error)")
            .font(.callout).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 8)
      Toggle("Enable \(task.title)", isOn: Binding(get: { task.enabled }, set: { on in
        Task { await Automations.shared.setEnabled(task, on, on: server, model: model) }
      }))
      .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(!isOnline)
      Menu("Actions for \(task.title)", systemImage: "ellipsis") { actions }
        .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
    .padding(.vertical, 5)
    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    .contentShape(.rect)
    .contextMenu { actions }
    .accessibilityElement(children: .contain)
    .accessibilityAction(named: "Edit") { edit() }
  }

  private func edit() {
    if isOnline, task.schedule.isKnown { PageState.shared.edit(task, on: server, model: model) }
  }

  @ViewBuilder private var actions: some View {
    Button("Edit…", systemImage: "pencil", action: edit).disabled(!isOnline || !task.schedule.isKnown)
    if task.schedule.isWebhook {
      Button("Deliveries…", systemImage: "tray.full") { PageState.shared.sheet = .deliveries(DeliveriesModel(server: server, task: task)) }
        .disabled(!isOnline)
    } else {
      Button("Run Now", systemImage: "play") { Task { await Automations.shared.runNow(task, on: server, model: model) } }
        .disabled(!isOnline || task.status == "running")
    }
    Divider()
    Button("Delete…", systemImage: "trash", role: .destructive) { PageState.shared.deleting = (server.id, task) }.disabled(!isOnline)
  }

  /// The thread it posts to, and the one that made it.
  @ViewBuilder private var links: some View {
    let bound = task.mode == "new_thread" ? nil : task.threadId
    let maker = task.createdFromThreadId.flatMap { $0 == bound ? nil : $0 }
    if bound != nil || maker != nil {
      HStack(spacing: 12) {
        if let bound {
          Button(server.shell.threads[bound]?.title ?? "Its thread", systemImage: "bubble.left.and.bubble.right") {
            Threads.open(bound, environment: nil, from: server, model: model)
          }
        }
        if let maker {
          Button("Scheduled by \(task.createdFromTitle ?? server.shell.threads[maker]?.title ?? "a thread")", systemImage: "arrow.turn.down.right") {
            Threads.open(maker, environment: nil, from: server, model: model)
          }
        }
      }
      .buttonStyle(.link).font(.callout).lineLimit(1)
    }
  }
}
