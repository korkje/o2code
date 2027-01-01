import Foundation
import O2Core
import T3Kit

/// Stand-ins for clicks, so a test run can drive this part unseen.
extension GitFeature {
  /// `git:<what>` steps for dev/studio.sh, such as `git:commit` or `git:state:label`.
  static func addStudioSteps(to app: inout Extensions) {
    // Puts a row on the details card or takes it off, as its menu does.
    app.studioSteps["card-item"] = { value, _, model in
      let parts = value.split(separator: "=").map(String.init)
      if let item = CardItem(rawValue: parts[0]) { Choices.shared.show(item, parts.last != "off") } else { print("no card item \(value)") }
    }
    app.studioSteps["git"] = { value, _, model in
      let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
      let argument = parts.count > 1 ? parts[1] : ""
      let center = GitCenter.shared
      let place = model.gitPlace
      let repo = place.flatMap { center.watch.repo(at: $0) }
      switch parts.first ?? "" {
      case "state":
        guard let place, let repo else { return print("[\(argument)] no status; problem", center.watch.problem ?? "none") }
        let activity = center.activity(place.checkout)
        let step = NextStep.resolve(repo, busy: activity.isBusy)
        print(
          "[\(argument)] branch", repo.branch ?? "-", "| changes", repo.hasChanges, "| ahead", repo.ahead, "behind", repo.behind, "| next",
          step.title, step.reason.map { "(\($0))" } ?? "", "| menu",
          MenuAction.all(repo, busy: activity.isBusy).map { item in item.reason.map { "\(item.title) (\($0))" } ?? item.title },
          "| running", activity.progress?.label ?? "-", "| done", activity.done.map { "\($0.title) / \($0.detail ?? "")" } ?? "-",
          "| failure", activity.failure.map(\.text) ?? "-", "| asks", center.warning?.copy.title ?? "-", "| problem", model.problem ?? "none")
      case "next": if let place, let repo { center.perform(NextStep.resolve(repo, busy: false).kind, at: place, repo: repo, model: model) }
      case "run":
        // action|message|file,file
        let fields = argument.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        if let place, let repo, let action = StackedAction(rawValue: fields[0]) {
          center.warning = center.run(
            action, at: place, repo: repo, model: model, message: fields.count > 1 ? fields[1] : "",
            files: fields.count > 2 ? fields[2].split(separator: ",").map(String.init) : nil)
        }
      case "proceed": center.warning?.proceed(); center.warning = nil
      case "feature": center.warning?.onFeatureBranch(); center.warning = nil
      case "cancel-warning": center.warning = nil
      case "commit": if let place { center.sheet = .commit(place) }
      case "output": if let place { center.sheet = .output(place.checkout) }
      case "branches": center.showsBranches = true
      case "branches-sheet": if let place { center.sheet = .branches(place) }
      case "close": (center.sheet, center.showsBranches, center.warning) = (nil, false, nil)
      case "publish":
        // Made-up hosts, so a picture never shows a real account.
        center.madeUpDiscovery = sampleHosts
        if let place { center.sheet = .publish(place) }
      case "switch", "create":
        guard let thread = model.selectedThread, let project = model.project(thread.projectRef), let connection = model.server?.connection
        else { return print("no thread") }
        if parts.first == "create" { return center.createBranch(argument, thread: thread, project: project, model: model) }
        let result = try? await connection.call(
          "vcs.listRefs", ["cwd": .string(thread.worktree ?? project.path), "query": .string(argument), "limit": 100])
        guard let branch = (result?["refs"]?.array ?? []).compactMap(Branch.init).first(where: { $0.name == argument })
        else { return print("no branch \(argument)") }
        center.select(branch, thread: thread, project: project, model: model)
      case "remove-worktree", "force-remove-worktree":
        guard let thread = model.selectedThread, let project = model.project(thread.projectRef) else { return print("no thread") }
        let result = try? await model.server?.connection?.call("vcs.listRefs", ["cwd": .string(project.path), "limit": 100])
        guard
          let path = (result?["refs"]?.array ?? []).compactMap(Branch.init).compactMap(\.worktree)
            .first(where: { ($0 as NSString).lastPathComponent == argument })
        else { return print("no worktree \(argument)") }
        center.removeWorktree(path, project: project, force: parts.first == "force-remove-worktree", model: model) { failed in
          print("remove worktree:", failed ?? "removed")
        }
      case "pin":
        // Stands in for picking from "Other Repositories…", a menu no test opens.
        guard let thread = model.selectedThread, let project = model.project(thread.projectRef) else { return print("no thread") }
        center.pins[thread.ref] = argument.split(separator: ",").map { project.path + "/" + $0 }
      case "scripts":
        guard let context = Scripts.shared.context(model) else { return print("no context") }
        print(
          "scripts:", Scripts.shared.scripts(context).map { script in
            "\(script.id)=\(script.menuName) \(Scripts.shared.keys(script.id, on: context.server.id)?.label ?? "")"
          }, "| primary", Scripts.shared.primary(context)?.id ?? "-", "| t3.json",
          ProjectFile.importable(Scripts.shared.file[context.project.ref] ?? [], into: Scripts.shared.scripts(context)).map(\.name),
          "| problem", model.problem ?? "none")
      case "script":
        guard let context = Scripts.shared.context(model) else { return print("no context") }
        let script = Scripts.shared.scripts(context).first { $0.id == argument }
        center.sheet = .script(
          ScriptDraft(
            server: context.server.id, projectId: context.project.id, scriptId: script?.id,
            script: script ?? Script(id: "", name: "", command: ""), keys: script.flatMap { Scripts.shared.keys($0.id, on: context.server.id) }))
      case "add-script", "import-script", "delete-script", "run-script":
        guard let context = Scripts.shared.context(model) else { return print("no context") }
        let scripts = Scripts.shared.scripts(context)
        do {
          switch parts.first {
          case "add-script":
            // Name|command|key
            let fields = argument.split(separator: "|").map(String.init)
            guard fields.count > 1 else { return print("add-script needs Name|command") }
            try await Scripts.shared.save(
              ScriptDraft(
                server: context.server.id, projectId: context.project.id, script: Script(id: "", name: fields[0], command: fields[1]),
                keys: fields.count > 2 ? Keys(key: fields[2], command: true, shift: true) : nil), model: model)
          case "import-script":
            guard let offered = Scripts.shared.file[context.project.ref]?.first(where: { $0.name == argument }) else {
              return print("not in t3.json")
            }
            try await Scripts.shared.save(
              ScriptDraft(server: context.server.id, projectId: context.project.id, script: offered), model: model)
          case "delete-script":
            try await Scripts.shared.delete(argument, project: context.project.id, server: context.server, model: model)
          default:
            guard let script = scripts.first(where: { $0.id == argument }) else { return print("no script \(argument)") }
            await Scripts.shared.run(script, context, model: model)
          }
        } catch { print("script step failed:", Failures.describe(error)) }
      default: print("unknown git step \(value)")
      }
    }
  }

  private static let sampleHosts: JSON = [
    "sourceControlProviders": [
      [
        "kind": "github", "status": "available", "installHint": "",
        "auth": ["status": "authenticated", "account": ["_tag": "Some", "value": "dev"], "host": ["_tag": "None"], "detail": ["_tag": "None"]],
      ],
      [
        "kind": "gitlab", "status": "missing", "installHint": "Install the GitLab CLI (glab) on the server.",
        "auth": ["status": "unknown", "account": ["_tag": "None"], "host": ["_tag": "None"], "detail": ["_tag": "None"]],
      ],
    ]
  ]
}
