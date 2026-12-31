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
    addLinkSteps(to: &app)
  }

  /// `links:<what>[:<argument>]`, for Settings. A machine is named by part of its name or its address.
  private static func addLinkSteps(to app: inout Extensions) {
    app.studioSteps["links"] = { value, _, model in
      let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
      let (what, argument) = (parts.first ?? "", parts.count > 1 ? parts[1] : "")
      let store = HandoffStore.shared
      @MainActor func machine(_ text: String) -> Server? {
        model.servers.first { $0.name.localizedStandardContains(text) || $0.id.contains(text) }
      }
      /// `<machine>=<link>`: the link on that machine whose name holds the text.
      @MainActor func link() -> (Server, PeerLink)? {
        let wanted = argument.split(separator: "=", maxSplits: 1).map(String.init)
        guard wanted.count == 2, let server = machine(wanted[0]),
          let link = store.lists[server.id]?.links.first(where: { $0.label.localizedStandardContains(wanted[1]) })
        else {
          print("no link \(argument)")
          return nil
        }
        return (server, link)
      }
      switch what {
      case "read":
        for server in model.servers { await store.readLinks(server) }
      case "open": if let server = machine(argument) { store.linkForm = LinkForm(server: server.id, model: model) }
      case "change": if let (server, link) = link() { store.linkForm = LinkForm(server: server.id, link: link, model: model) }
      case "target": store.linkForm?.target = machine(argument)?.id
      case "access": store.linkForm?.access = LinkAccess(argument)
      // T3 never links through loopback by name, and test servers have nothing else.
      case "address": store.linkForm?.address = argument
      case "link": if let form = store.linkForm { await store.makeLink(form, in: model) }
      case "cancel": (store.linkForm, store.forgetting) = (nil, nil)
      case "ask", "forget":
        guard let (server, link) = link() else { return }
        let forget = HandoffStore.Forget(server: server.id, environmentId: link.environmentId, label: link.label)
        if what == "ask" { store.forgetting = forget } else { await store.forget(forget, in: model) }
      case "policy":
        if let server = machine(argument) {
          store.apply(policy: ["organization": "Example Co", "limits": ["linkedEnvironments": false]], to: server.id)
        }
      case "state":
        for server in model.servers {
          let links = store.lists[server.id]?.links.map { "\($0.label) \($0.access.value) \($0.health(now: .now).text) \($0.urls)" }
          print(
            "[\(argument)]", server.name, server.id, "| offers", store.offersLinks(server), "| links", links ?? [],
            "| notice", store.notices[server.id] ?? "none")
        }
        print("  command", store.movable(model) != nil, "| sheet", store.linkForm != nil, "| problem", store.linkForm?.problem ?? model.problem ?? "none")
      default: print("unknown links step \(what)")
      }
    }
  }
}
