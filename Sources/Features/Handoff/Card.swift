import O2Core
import SwiftUI
import T3Kit

/// An agent's ask to move its thread: the person picks the machine and moves it, or declines.
struct RequestToMove: View {
  @Environment(AppModel.self) private var model
  @Bindable var form: MoveForm

  var body: some View {
    let store = HandoffStore.shared
    let plan = form.plan(model)
    let machines = form.machines(model)
    let job = store.jobs[form.thread]
    let server = model.server(form.thread.server)
    let isOnline = server?.status == .online
    VStack(alignment: .leading, spacing: 10) {
      Label("Move this thread to another machine?", systemImage: "laptopcomputer.and.arrow.down").font(.headline)
      Text("It moves with its conversation and its code, uncommitted changes included. This copy becomes read-only.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Picker("Machine to continue on", selection: Binding(get: { plan.machine?.id }, set: { form.picked = $0 })) {
        if plan.machine == nil { Text(form.load == .loading ? "Asking linked machines…" : "Choose a Machine").tag(String?.none) }
        ForEach(machines) { machine in
          let name = machine.isLinked ? machine.label : "\(machine.label) (not linked yet)"
          Text(machine.canTake ? name : "\(name): \(machine.reason ?? "")").tag(Optional(machine.id)).selectionDisabled(!machine.canTake)
        }
      }
      .labelsHidden().fixedSize()
      .disabled(job != nil || machines.isEmpty)
      MoveDetails(form: form, plan: plan).disabled(job != nil)
      if let problem = store.linksOff[form.thread.server] ?? store.problems[form.thread] ?? loadProblem {
        Label(problem, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true)
      } else if case .loaded = form.load, machines.isEmpty {
        Text("This machine has no linked machines. Connect to another machine under Settings.").font(.callout).foregroundStyle(.secondary)
      }
      HStack(spacing: 8) {
        if let job { Progress(job: job) }
        Spacer()
        Button("Not Now") { if let request = form.request { Task { await store.decline(form.thread, request.id, in: model) } } }
          .disabled(job != nil || !isOnline)
        Button(plan.clone != nil && plan.project == nil ? "Add Project and Move" : plan.needsLink ? "Link and Move" : "Move") {
          if let move = form.move(model) { Task { await store.start(move, in: model) } }
        }
        .buttonStyle(.glassProminent)
        .disabled(job != nil || !isOnline || !plan.canMove || plan.machine == nil)
      }
      .controlSize(.large)
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Move this thread")
    .task(id: server?.connection.map(ObjectIdentifier.init)) { await form.read(model) }
  }

  private var loadProblem: String? { if case .failed(let message) = form.load { message } else { nil } }
}

/// What is being done for a move before the server has it.
struct Progress: View {
  let job: HandoffStore.Job

  var body: some View {
    HStack(spacing: 6) {
      ProgressView().controlSize(.small)
      Text(text).font(.callout).foregroundStyle(.secondary).monospacedDigit()
    }
    .accessibilityElement(children: .combine)
  }

  private var text: String {
    switch job {
    case .linking(let label): "Linking to \(label)…"
    case .adding(let label, let percent, _, _): percent.map { "Adding the project to \(label)… \($0)%" } ?? "Adding the project to \(label)…"
    case .starting(let label): "Moving to \(label)…"
    }
  }
}

/// The card for the latest request this thread's agent waits on.
struct PendingMoveRequest: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadModel
  @State private var form: MoveForm?

  var body: some View {
    // Forks inherit the request, and only the thread that asked can move.
    let asked = thread.detail.entries.last(where: \.isMoveRequest)
    if let asked {
      ZStack {
        if let form, form.request?.id == asked.id { RequestToMove(form: form) } else { Color.clear.frame(height: 0) }
      }
      .task(id: "\(asked.id) \(model.server(thread.id.server)?.status == .online)") {
        guard form?.request?.id != asked.id, let connection = model.server(thread.id.server)?.connection else { return }
        let reply = try? await connection.call(
          "orchestration.getTurnItem", ["threadId": .string(thread.id.id), "itemId": .string(asked.id)], limit: .seconds(30))
        guard let request = reply?["item"].flatMap(MoveRequest.init), request.status == "pending" else { return }
        form = MoveForm(thread: thread.id, request: request)
        HandoffStore.shared.card = form
      }
    }
  }
}
