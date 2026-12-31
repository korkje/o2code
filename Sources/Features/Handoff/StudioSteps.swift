import Foundation
import O2Core
import T3Kit

/// Stand-ins for clicks, so a test run can drive this part unseen.
extension HandoffFeature {
  /// `handoff:<what>[:<argument>]` for dev/studio.sh. The form is the open sheet's, else the agent's card.
  static func addStudioSteps(to app: inout Extensions) {
    app.studioSteps["handoff"] = { value, _, model in
      let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
      let (what, argument) = (parts.first ?? "", parts.count > 1 ? parts[1] : "")
      let store = HandoffStore.shared
      let form = store.sheet ?? store.card
      let thread = model.openThread?.id
      switch what {
      // The copy of a thread on a named machine: `goto:Studio:Sync`.
      case "goto":
        let wanted = argument.split(separator: ":", maxSplits: 1).map(String.init)
        if let server = model.servers.first(where: { $0.name == wanted.first }), wanted.count > 1,
          let found = server.shell.threads.values.first(where: { $0.title.localizedStandardContains(wanted[1]) })
        {
          model.destination = .thread(found.ref)
        } else {
          print("no thread \(argument)")
        }
      case "read":
        for _ in 0..<100 where form?.load == .loading { try? await Task.sleep(for: .milliseconds(100)) }
      case "pick":
        if let machine = form?.machines(model).first(where: { $0.label.localizedStandardContains(argument) }) {
          form?.picked = machine.id
        } else {
          print("no machine \(argument)")
        }
      case "project":
        if let form, let machine = form.plan(model).machine,
          let project = form.plan(model).candidates.first(where: { $0.title.localizedStandardContains(argument) })
        {
          form.pickedProject[machine.environmentId] = project.id
        } else {
          print("no project \(argument)")
        }
      case "access": if let mode = RuntimeMode(rawValue: argument) { form?.access = mode }
      case "path": form?.clonePath = argument
      case "move":
        guard let form, let move = form.move(model) else { return print("nothing to move") }
        if store.sheet != nil { store.sheet = nil }
        // Not waited for, so the steps after it can look at the move under way.
        Task { await store.start(move, in: model) }
      case "cancel": store.sheet = nil
      case "decline": if let request = form?.request, let thread { await store.decline(thread, request.id, in: model) }
      case "keep": if let thread { await store.keep(thread, in: model) }
      case "retry": if let thread { store.ask(thread) }
      case "dismiss":
        if let thread, let departure = model.thread(thread)?.departure { await store.dismiss(thread, departure.handoffId, in: model) }
      case "adopt": if let thread { await store.adopt(thread, in: model) }
      case "open-there":
        if let thread, let departure = model.thread(thread)?.departure { await store.open(departure, from: thread, in: model) }
      case "state":
        let facts = thread.flatMap(model.thread)
        let plan = form?.plan(model)
        print(
          "[\(argument)] thread:", model.selectedThread?.title ?? "none", "on", model.server?.name ?? "-",
          "| departure", facts?.departure.map { "\($0.state.rawValue) \($0.label) \($0.lastError ?? "")" } ?? "none",
          "| command", store.movable(model) != nil, "| sheet", store.sheet != nil, "| job", thread.flatMap { store.jobs[$0] }.map { String(describing: $0) } ?? "none",
          "| machines", form?.machines(model).map { "\($0.label)\($0.isLinked ? "" : " (unlinked)") \($0.reason ?? "ok")" } ?? [],
          "| picked", plan?.machine?.label ?? "-", "needs project", plan?.needsProject ?? false, "project", plan?.project?.title ?? plan?.matched?.title ?? "-",
          "| clone", plan?.clone?.path ?? "-", "| can move", plan?.canMove ?? false,
          "| problem", model.problem ?? thread.flatMap { store.problems[$0] } ?? "none")
      default: print("unknown handoff step \(what)")
      }
    }
  }
}
