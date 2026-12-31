import O2Core
import SwiftUI
import T3Kit

struct ThreadView: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadModel
  @State private var find = ThreadFind()

  var body: some View {
    GeometryReader { outer in
      let reserve = Column.reserve(for: outer.size.width, showsDetails: model.showsDetails)
      GeometryReader { inner in
        TranscriptView(thread: thread, insets: inner.safeAreaInsets, reserve: reserve, find: find)
          .ignoresSafeArea(edges: .vertical)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) { bottom.padding(.trailing, reserve).background { fade } }
      .overlay(alignment: .topTrailing) {
        VStack(spacing: 10) {
          if find.isShown { ThreadFindBar(find: find) }
          if reserve > 0, let summary = model.selectedThread { DetailsCard(thread: summary) }
        }
        .frame(width: Column.card).padding([.top, .trailing], 16)
      }
      .onAppear { ThreadFind.front = find }
      .overlay {
        if let error = thread.error {
          ContentUnavailableView("Couldn’t Open This Thread", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if !thread.detail.isLoaded {
          ProgressView().controlSize(.small)
        }
      }
    }
    .alert("Edit from Here?", isPresented: .init(get: { model.rewinding != nil }, set: { if !$0 { model.rewinding = nil } }), presenting: model.rewinding) { entry in
      Button(model.canRestoreFiles(thread, to: entry) ? "Keep Files" : "Go Back") { model.rewind(thread, to: entry, restoringFiles: false) }
      if model.canRestoreFiles(thread, to: entry) {
        Button("Restore Files Too", role: .destructive) { model.rewind(thread, to: entry, restoringFiles: true) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { entry in
      Text(
        "The conversation goes back to before this message, and its text returns to the message box."
          + (model.canRestoreFiles(thread, to: entry) ? " Restoring the files also undoes edits you made yourself." : " Files stay as they are."))
    }
  }

  /// Text fades out behind the composer instead of showing below it.
  private var fade: some View {
    let paper = Color(nsColor: .textBackgroundColor)
    return LinearGradient(stops: [.init(color: paper.opacity(0), location: 0), .init(color: paper, location: 0.6)], startPoint: .top, endPoint: .bottom)
      .ignoresSafeArea().allowsHitTesting(false)
  }

  private var askingChildId: String? {
    guard thread.pending.isEmpty else { return nil }
    return model.server?.shell.listed.first { $0.id == thread.id.id }?.askingChildId
  }

  private var bottom: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let run = thread.detail.activeRun, thread.pending.isEmpty { WorkingLine(since: run.startedAt) }
      ForEach(thread.pending.prefix(1)) { request in
        RequestCard(threadId: thread.id.id, request: request, waiting: thread.pending.count - 1).id(request.id)
      }
      if let child = askingChildId {
        HStack {
          Label("A subagent needs your answer", systemImage: "person.2.wave.2")
          Spacer()
          Button("Open") { model.destination = .thread(Ref(server: thread.id.server, id: child)) }.buttonStyle(.glassProminent)
        }
        .padding(.horizontal, 16).padding(.vertical, 10).glassEffect(.regular, in: .rect(cornerRadius: 20))
      }
      let queued = thread.detail.queued
      if !queued.isEmpty { WaitingMessages(threadId: thread.id.id, messages: queued, activeRunId: thread.detail.activeRun?.id) }
      MessageBox(isRunning: thread.detail.activeRun != nil)
    }
    .frame(maxWidth: Column.text)
    .padding(.horizontal, Column.margin).padding(.bottom, 16).padding(.top, 8)
    .frame(maxWidth: .infinity)
  }
}

/// Messages sent after the running turn, with a way to take them back.
private struct WaitingMessages: View {
  @Environment(AppModel.self) private var model
  let threadId: String
  let messages: [ThreadDetail.Waiting]
  let activeRunId: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(messages.prefix(3)) { message in
        HStack(spacing: 10) {
          Label(message.text, systemImage: "clock").lineLimit(1).foregroundStyle(.secondary)
          Spacer()
          if let activeRunId {
            Button("Send Now", systemImage: "arrow.up") {
              model.run(.sendQueuedNow(threadId: threadId, runId: message.id, activeRunId: activeRunId))
            }
            .labelStyle(.iconOnly).help("Give it to the running turn now")
          }
          Button("Remove", systemImage: "xmark") { model.run(.unqueue(threadId: threadId, runId: message.id)) }.labelStyle(.iconOnly).help("Don’t send")
        }
      }
      if messages.count > 3 { Text("\(messages.count - 3) more waiting").font(.callout).foregroundStyle(.secondary) }
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, 16).padding(.vertical, 10)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
  }
}

private struct WorkingLine: View {
  let since: Date?

  var body: some View {
    TimelineView(.periodic(from: since ?? .now, by: 1)) { context in
      HStack(spacing: 6) {
        ProgressView().controlSize(.mini)
        Text(since.map { "Working for \(Transcript.format(duration: context.date.timeIntervalSince($0)))" } ?? "Working")
          .monospacedDigit()
      }
      .font(.callout).foregroundStyle(.secondary)
      .padding(.horizontal, 10).padding(.vertical, 5)
      .glassEffect()
    }
  }
}

struct NewThreadView: View {
  @Environment(AppModel.self) private var model
  let project: Ref?

  var body: some View {
    VStack(spacing: 14) {
      Spacer()
      Text("What should we work on?").font(.largeTitle.weight(.semibold))
      Menu {
        ForEach(model.servers) { server in
          // Sections name the machine only when there is a choice.
          Section(model.servers.count > 1 ? server.name : "") {
            ForEach(model.projects.filter { $0.serverId == server.id }, id: \.ref) { project in
              Button(project.title) { model.destination = .newThread(project.ref) }
            }
          }
        }
      } label: {
        let title = model.project(project)?.title ?? "Choose a Project"
        if model.servers.count > 1, let name = model.server?.name { Text("\(title) on \(name)") } else { Text(title) }
      }
      .fixedSize().controlSize(.large)
      Spacer()
      MessageBox(isRunning: false)
    }
    .frame(maxWidth: Column.text)
    .padding(.horizontal, Column.margin).padding(.bottom, 16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct MessageBox: View {
  let isRunning: Bool

  var body: some View {
    if let composer = Extensions.app.composer { composer(isRunning) } else { Text("This build has no message box.").foregroundStyle(.secondary) }
  }
}
