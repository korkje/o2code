import AppKit
import Foundation
import O2Core
import T3Kit

/// Stand-ins for clicks, so a test run can drive this part unseen.
extension WorkflowsFeature {
  /// `flows:<what>` steps for dev/studio.sh, such as `flows:run:Release` or `flows:state:label`.
  static func addStudioSteps(to app: inout Extensions) {
    app.studioSteps["flows"] = { value, window, model in
      let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
      let argument = parts.count > 1 ? parts[1] : ""
      let state = PageState.shared
      let automations = Automations.shared
      automations.follow(model)
      guard let server = state.server(model) else { return print("no server") }
      let feed = automations.feed(server.id)
      let run = feed.snapshot.runs.first { $0.id == state.runId }
      @MainActor func question() -> WorkflowQuestion? {
        let picked = state.runId
        return feed.snapshot.questions.first { $0.runId == picked } ?? feed.snapshot.questions.first
      }
      @MainActor func task() -> ScheduledTask? { feed.tasks.first { $0.title.localizedStandardContains(argument) } }
      @MainActor func editor() -> EditorModel? { if case .editor(let editor) = state.sheet { editor } else { nil } }
      switch parts.first ?? "" {
      case "state":
        let groups = RunGroups(workflows: feed.snapshot.workflows, runs: feed.snapshot.runs, questions: feed.snapshot.questions)
        print(
          "[\(argument)] workflows", feed.workflows, "schedules", feed.schedules, "| problem", model.problem ?? "none", "|",
          groups.list(.all).map { "\($0.run.title) [\(RunState($0).word): \($0.now)]" }, "| tasks",
          feed.tasks.map { "\($0.title) (\(ScheduleWords.line($0, timeZone: feed.timeZone))) \($0.status) \($0.lastRunError ?? "")" })
      case "section": if let section = PageState.Section(rawValue: argument) { state.section = section }
      case "tab": state.tab = RunTab(rawValue: argument)
      case "filter": state.filter = argument
      case "workflow": state.workflow = argument.isEmpty ? nil : argument
      case "run":
        guard let found = feed.snapshot.runs.first(where: { $0.title.localizedStandardContains(argument) || $0.id == argument })
        else { return print("no run \(argument)") }
        state.runId = found.id
      case "back": state.runId = nil
      case "key":
        let key = argument == "return" ? "\r" : argument
        print("key \(argument):", state.press(key, feed: feed, server: server.id), "picked \(state.runId ?? "first") armed \(state.armed?.choice ?? "-")")
      case "file":
        let definitions = Definitions.shared
        switch argument.split(separator: "=", maxSplits: 1).map(String.init) {
        case let parts where parts.first == "new": definitions.create(parts.last ?? "new.ts", on: server.id)
        case let parts where parts.first == "save": await definitions.save(parts.last ?? "", on: server, model: model)
        case let parts where parts.first == "delete": await definitions.delete(parts.last ?? "", on: server, model: model)
        // type=name|text puts text at the end of a draft.
        case let parts where parts.first == "type":
          let fields = (parts.last ?? "").split(separator: "|", maxSplits: 1).map(String.init)
          if fields.count == 2 { definitions.drafts[Definitions.key(server.id, fields[0])]?.text += fields[1] }
        default: definitions.selected[server.id] = argument
        }
      case "answer":
        // choice|reason
        let fields = argument.split(separator: "|").map(String.init)
        guard let question = question(), let choice = fields.first else { return print("no question") }
        _ = await automations.answer(question, choice: choice, reason: fields.count > 1 ? fields[1] : "", on: server, model: model)
      case "resume": if let run { await automations.resume(run.id, on: server, model: model) }
      case "stop": if let run { state.stopping = (server.id, run) }
      case "cancel": if let run { await automations.cancel(run.id, on: server, model: model) }
      case "thread":
        // The thread of a step, by the step's name.
        guard let id = state.runId, let connection = server.connection,
          let value = try? await connection.call("workflows.get", ["runId": .string(id)]), let detail = RunDetail(value),
          let step = detail.steps.first(where: { $0.name == argument }), let thread = step.threadId
        else { return print("no step \(argument)") }
        Threads.open(thread, environment: step.environmentId, from: server, model: model, beside: true)
      case "link":
        model.open(link: URL(string: "/workflows?env=\(server.environmentId ?? "")&run=\(argument)")!)
      case "start": state.sheet = .start(StartModel(server: server, workflow: argument))
      case "input": if case .start(let start) = state.sheet { start.input = argument }
      case "ask-agent": if case .start(let start) = state.sheet { state.sheet = nil; start.askAgent(model: model) }
      case "command": if case .start(let start) = state.sheet { print("command:", start.command ?? "invalid") }
      case "new": state.edit(nil, on: server, model: model, template: ScheduleTemplate.all.first { $0.id == argument })
      case "edit": if let task = task() { state.edit(task, on: server, model: model) } else { print("no task \(argument)") }
      case "set":
        // field=value on the open form.
        let fields = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let editor = editor(), fields.count == 2 else { return print("no form") }
        let text = fields[1]
        switch fields[0] {
        case "title": editor.draft.title = text
        case "prompt": editor.draft.prompt = text.replacingOccurrences(of: "\\n", with: "\n")
        case "kind":
          if let kind = ScheduleKind(rawValue: text) {
            editor.draft.kind = kind
            if kind == .once, editor.draft.runAt.isEmpty { editor.draft.runAt = LocalTime.text(LocalTime.nextHour(after: .now)) }
          }
        case "minutes": editor.draft.intervalMinutes = text
        case "time": editor.draft.timeOfDay = text
        case "at": editor.draft.runAt = text
        case "mode": editor.draft.threadMode = text
        case "thread":
          editor.draft.threadId = server.shell.threads.values.first { $0.title.localizedStandardContains(text) }?.id ?? ""
        case "workspace": editor.draft.workspaceMode = text
        case "send": editor.draft.sendMode = text
        case "signature": editor.draft.signatureEnabled = text == "on"
        case "secret": editor.draft.signatureSecret = text
        case "filter":
          // path|op|value
          let row = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
          if row.count == 3 { editor.draft.filters.append(FilterDraft(path: row[0], op: row[1], value: row[2])) }
        case "enabled": editor.draft.enabled = text == "true"
        default: print("unknown field \(fields[0])")
        }
      case "save":
        guard let editor = editor(), let server = model.server(editor.serverId) else { return print("no form") }
        await editor.save(on: server, feed: automations.feed(server.id))
        print("save:", editor.error.map { "\($0.title): \($0.text)" } ?? "saved")
        if editor.isDone { state.sheet = nil }
      case "enable", "disable":
        if let task = task() { await automations.setEnabled(task, parts.first == "enable", on: server, model: model) }
      case "run-now": if let task = task() { await automations.runNow(task, on: server, model: model) }
      case "delete": if let task = task() { await automations.delete(task, on: server, model: model) }
      case "ask-delete": if let task = task() { state.deleting = (server.id, task) }
      case "rotate": if let task = task() { await automations.rotateWebhook(task, on: server, model: model) }
      case "deliveries": if let task = task() { state.sheet = .deliveries(DeliveriesModel(server: server, task: task)) }
      case "delivery":
        if case .deliveries(let deliveries) = state.sheet { deliveries.selected = deliveries.deliveries?.first?.id }
      case "scroll":
        // The form of the sheet, which is kept unshown, so its lower half can be pictured.
        @MainActor func scroll(_ view: NSView) {
          if let scroll = view as? NSScrollView, let document = scroll.documentView, document.frame.height > scroll.contentSize.height {
            let y = min(CGFloat(Double(argument) ?? 0), document.frame.height - scroll.contentSize.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? y : document.frame.height - scroll.contentSize.height - y))
            scroll.reflectScrolledClipView(scroll.contentView)
          }
          view.subviews.forEach(scroll)
        }
        for sheet in NSApp.windows where sheet !== window { sheet.contentView.map(scroll) }
      case "close": (state.sheet, state.deleting, state.stopping) = (nil, nil, nil)
      case "on": await automations.turnOnWorkflows(on: server, model: model)
      case "off":
        await automations.call(
          "server.updateSettings", ["patch": ["workflowsEnabled": false]], on: server, model: model, failure: "Could not turn workflows off")
      default: print("unknown workflows step \(value)")
      }
    }
  }
}
