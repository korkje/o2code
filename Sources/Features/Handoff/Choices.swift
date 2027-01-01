import O2Core
import SwiftUI
import T3Kit

extension RuntimeMode {
  /// The names the message box uses, with T3's description of each.
  var access: (name: String, detail: String) {
    switch self {
    case .askFirst: ("Supervised", "Ask before commands and file changes.")
    case .acceptEdits: ("Auto-Accept Edits", "Auto-approve edits, ask before other actions.")
    case .auto: ("Auto", "Supported providers approve routine actions; others still ask.")
    case .fullAccess: ("Full Access", "Allow commands and edits without prompts.")
    }
  }
}

/// What a machine that is not linked yet, or lacks the project, needs before the thread can move.
struct MoveDetails: View {
  @Environment(AppModel.self) private var model
  @Bindable var form: MoveForm
  let plan: MoveForm.Plan

  var body: some View {
    if let machine = plan.machine {
      VStack(alignment: .leading, spacing: 10) {
        if !machine.isLinked {
          let here = model.server(form.thread.server)?.name ?? "This machine"
          Text(
            "\(here) is not linked to \(machine.label) yet. Moving the thread links them first, with a code this app creates there. Choose what agents on \(here) may do there."
          )
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          Picker("Access there", selection: $form.access) {
            ForEach(RuntimeMode.allCases, id: \.self) { Text($0.access.name).tag($0) }
          }
          .fixedSize()
          Text(
            "\(form.access.access.detail) An agent never gets more access there than its own mode here. Below full access, it can change only threads this link started, not that machine’s own threads, projects or settings."
          )
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if plan.needsProject {
          if !plan.candidates.isEmpty {
            Picker("Project there", selection: project(machine)) {
              // With a clone on offer, choosing none of these makes one.
              Text(plan.clone.map { "New Clone of \($0.title)" } ?? "Choose a Project").tag(String?.none)
              ForEach(plan.candidates) { Text("\($0.title) · \(Self.short($0.path))").tag(Optional($0.id)) }
            }
          }
          if let clone = plan.clone, plan.project == nil {
            LabeledContent("Clone into") {
              TextField("Clone into", text: Binding(get: { clone.path }, set: { form.clonePath = $0 })).labelsHidden()
            }
            Text("\(machine.label) doesn’t have \(clone.title). It is cloned there first. Ignored files such as .env stay behind.")
              .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          } else if plan.candidates.isEmpty, plan.clone == nil {
            Text(plan.machine?.reason ?? "No project is available on \(machine.label).")
              .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        } else if let matched = plan.matched {
          LabeledContent("Project there") { Text("\(matched.title) · \(Self.short(matched.path))").lineLimit(1).truncationMode(.middle) }
        }
      }
    }
  }

  private func project(_ machine: MoveForm.Machine) -> Binding<String?> {
    Binding(get: { plan.project?.id }, set: { form.pickedProject[machine.environmentId] = $0 })
  }

  /// The end of a path says which folder it is.
  static func short(_ path: String) -> String {
    let parts = path.split(separator: "/")
    return parts.count > 3 ? "…/" + parts.suffix(2).joined(separator: "/") : path
  }
}

/// "Continue on Another Machine": where the thread goes, then off it goes.
struct MoveSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @Bindable var form: MoveForm

  var body: some View {
    let plan = form.plan(model)
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Continue on Another Machine").font(.headline)
        Text("The thread moves with its conversation and its code, including commits you have not pushed and uncommitted changes. This copy becomes read-only.")
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      content(plan)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(title(plan)) { move() }.keyboardShortcut(.defaultAction).disabled(!plan.canMove || plan.machine == nil)
      }
    }
    .padding(20)
    .frame(width: 460)
    .task(id: model.server(form.thread.server)?.connection.map(ObjectIdentifier.init)) { await form.read(model) }
  }

  @ViewBuilder private func content(_ plan: MoveForm.Plan) -> some View {
    if let off = HandoffStore.shared.linksOff[form.thread.server] {
      Label(off, systemImage: "lock").fixedSize(horizontal: false, vertical: true)
    } else {
      machineList(plan)
    }
  }

  @ViewBuilder private func machineList(_ plan: MoveForm.Plan) -> some View {
    switch form.load {
    case .loading:
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text("Asking linked machines…").foregroundStyle(.secondary)
      }
    case .failed(let message):
      VStack(alignment: .leading, spacing: 8) {
        Label(message, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
        Button("Try Again") {
          form.load = .loading
          Task { await form.read(model) }
        }
      }
    case .loaded:
      let machines = form.machines(model)
      if machines.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Text("This machine has no linked machines.")
          Text("Connect to another machine under Settings, then move the thread from here.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
      } else {
        Picker("Machine to continue on", selection: Binding(get: { plan.machine?.id }, set: { form.picked = $0 })) {
          ForEach(machines) { machine in
            VStack(alignment: .leading, spacing: 1) {
              Text(machine.isLinked ? machine.label : "\(machine.label) (not linked yet)")
              if let reason = machine.reason { Text(reason).font(.caption).foregroundStyle(.secondary) }
            }
            .tag(Optional(machine.id))
            .disabled(!machine.canTake)
          }
        }
        .pickerStyle(.radioGroup).labelsHidden()
        MoveDetails(form: form, plan: plan)
      }
    }
  }

  private func title(_ plan: MoveForm.Plan) -> String {
    guard let machine = plan.machine else { return "Move Thread" }
    if plan.clone != nil, plan.project == nil { return "Add Project and Move" }
    return plan.needsLink ? "Link and Move" : "Move to \(machine.label)"
  }

  /// The move outlasts the sheet: the thread's own notice shows how it goes.
  private func move() {
    guard let move = form.move(model) else { return }
    dismiss()
    Task { await HandoffStore.shared.start(move, in: model) }
  }
}
