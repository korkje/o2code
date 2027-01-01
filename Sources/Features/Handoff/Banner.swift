import O2Core
import SwiftUI
import T3Kit

/// What a thread says above the message box about moving: waiting, under way, moved or failed,
/// and an agent's request to move it.
struct HandoffBanner: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadModel

  var body: some View {
    let store = HandoffStore.shared
    let ref = thread.id
    let facts = model.thread(ref)?.moveFacts
    PendingMoveRequest(thread: thread)
    ForEach(thread.detail.entries.filter { $0.isLocal && $0.content == .linkRequest }) { entry in
      if let request = LinkRequest(entry.request) { LinkAsk(thread: ref, request: request).id(entry.id) }
    }
    if let departure = facts?.departure {
      switch departure.state {
      case .pending:
        Notice(title: "Moving to \(departure.label) when this turn ends", detail: "Sending a message keeps it here instead.") {
          Button("Keep It Here") { Task { await store.keep(ref, in: model) } }
        }
      case .departing:
        Notice(title: "Moving to \(departure.label)…", isBusy: true) {}
      case .departed:
        let there = store.destination(departure, in: model)
        Notice(
          title: "This thread continues on \(departure.label)",
          detail: there == nil ? "This copy is read-only. Connect to \(departure.label) under Settings to open it there." : "This copy is read-only."
        ) {
          if there != nil { Button("Open on \(departure.label)") { Task { await store.open(departure, from: ref, in: model) } } }
        }
      case .failed:
        if let job = store.jobs[ref] {
          Working(job: job, thread: ref)
        } else if !store.dismissed.contains(departure.handoffId) {
          Notice(title: "Could not move to \(departure.label)", detail: departure.lastError, symbol: "exclamationmark.triangle") {
            Button("Dismiss") { Task { await store.dismiss(ref, departure.handoffId, in: model) } }
            if let server = model.server(ref.server), store.offersLinks(server) { Button("Try Again") { store.ask(ref) } }
          }
        }
      }
    } else if let job = store.jobs[ref], !thread.detail.entries.contains(where: \.isMoveRequest) {
      // A card that asked says this itself.
      Working(job: job, thread: ref)
    } else if let facts, Rules.awaitsAdoption(ref.id, facts) {
      Notice(
        title: "This thread was moved here over a limited link",
        detail: "Its agent can change only what \(facts.linkLabel) started here and cannot use this machine’s links, until you make it a normal thread."
      ) {
        Button("Make It a Normal Thread") { Task { await store.adopt(ref, in: model) } }
      }
    }
  }
}

extension Entry {
  /// An agent's request to move, still waiting for its answer.
  var isMoveRequest: Bool { isLocal && content == .moveRequest }
}

/// An agent asks for a link to another machine. The person says which one, and what agents may do there.
private struct LinkAsk: View {
  @Environment(AppModel.self) private var model
  let thread: Ref
  let request: LinkRequest
  @State private var form: LinkForm?
  @State private var isDeclining = false
  @State private var problem: String?

  var body: some View {
    let server = model.server(thread.server)
    VStack(alignment: .leading, spacing: 10) {
      Label(request.title, systemImage: "link").font(.headline)
      if !request.reason.isEmpty { Text(request.reason).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
      if let problem = problem ?? HandoffStore.shared.linksOff[thread.server] { Label(problem, systemImage: "exclamationmark.triangle").font(.callout) }
      HStack {
        Spacer()
        Button("Decline") {
          guard let server else { return }
          isDeclining = true
          problem = nil
          Task {
            do { try await HandoffStore.shared.decline(request, on: server) } catch { problem = error.localizedDescription }
            isDeclining = false
          }
        }
        Button(request.url == nil && request.environmentId == nil ? "Choose Machine…" : "Review Link…") {
          form = LinkForm(server: thread.server, request: request, model: model)
        }
        .buttonStyle(.glassProminent)
      }
      .controlSize(.large).disabled(isDeclining || server?.status != .online)
    }
    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
    .accessibilityElement(children: .contain)
    .sheet(item: $form) { LinkSheet(form: $0).environment(model) }
  }
}

private struct Working: View {
  @Environment(AppModel.self) private var model
  let job: HandoffStore.Job
  let thread: Ref

  var body: some View {
    HStack {
      Progress(job: job)
      Spacer()
      if case .adding = job { Button("Cancel") { Task { await HandoffStore.shared.cancelAdding(thread, in: model) } } }
    }
    .padding(.horizontal, 16).padding(.vertical, 10).glassEffect(.regular, in: .rect(cornerRadius: 20))
  }
}

private struct Notice<Actions: View>: View {
  var title: String
  var detail: String?
  var symbol = "laptopcomputer.and.arrow.down"
  var isBusy = false
  @ViewBuilder var actions: Actions

  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        if isBusy {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(title).fontWeight(.medium)
          if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .combine)
      Spacer(minLength: 8)
      actions
    }
    .padding(.horizontal, 16).padding(.vertical, 10)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
  }
}
