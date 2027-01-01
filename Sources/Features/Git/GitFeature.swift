import AppKit
import O2Core
import SwiftUI
import T3Kit

/// Commit, push, pull, branches, worktrees and project scripts.
package enum GitFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.detailRows += [
      DetailRow("scripts", in: .machine, order: 30, item: .scripts) { _ in ScriptRow() },
      DetailRow("branch", in: .git, order: 10, item: .branch) { BranchRow(thread: $0) },
      DetailRow("gitAction", in: .git, order: 30, item: .gitActions) { ActionRow(thread: $0) },
      DetailRow("repositories", in: .git, order: 50, item: .repositories) { RepositoryRows(thread: $0).id($0.ref) },
    ]
    app.overlay { GitHost() }
    app.threadBanner { SetupBanner(thread: $0) }
    app.threadBanner { BranchBanner(thread: $0) }
    // The message box has T3's same command for where a new thread starts, so it keeps that half.
    let forNewThreads = app.commands.first { $0.id == "composer.branch" }
    app.commands.removeAll { $0.id == "composer.branch" }
    app.commands.append(switchBranch(else: forNewThreads))
    app.commands += commands
    addStudioSteps(to: &app)
  }

  private static func switchBranch(else forNewThreads: AppCommand?) -> AppCommand {
    AppCommand(
      "composer.branch", title: { model in
        model.selectedThread == nil ? forNewThreads?.title(model) ?? "Switch Branch…" : "Switch Branch…"
      }, symbol: "arrow.triangle.branch", menu: .thread, group: 40, shortcut: .init("g", [.command, .shift]),
      isAvailable: { model in
        model.selectedThread == nil ? forNewThreads?.isAvailable(model) ?? false : model.gitPlace != nil
      }
    ) { model in
      guard model.selectedThread != nil else { return forNewThreads?.run(model) ?? () }
      let center = GitCenter.shared
      guard let place = model.gitPlace else { return }
      // A narrow window has no card for the picker to hang from.
      if center.branchRowsShown > 0 { center.showsBranches.toggle() } else { center.sheet = .branches(place) }
    }
  }

  private static var commands: [AppCommand] {
    [
      AppCommand(
        "git.nextStep", title: { model in
          let repo = model.gitPlace.flatMap { GitCenter.shared.watch.repo(at: $0) }
          return NextStep.resolve(repo, busy: false).title
        }, symbol: "arrow.up.circle", menu: .thread, group: 40,
        isAvailable: { model in status(model).map { $0.repo.isRepo && NextStep.resolve($0.repo, busy: false).reason == nil && !$0.busy } ?? false }
      ) { model in
        guard let status = status(model) else { return }
        GitCenter.shared.perform(NextStep.resolve(status.repo, busy: false).kind, at: status.place, repo: status.repo, model: model)
      },
      AppCommand(
        "git.commit", "Commit…", symbol: "checkmark.circle", menu: .thread, group: 40,
        isAvailable: { model in status(model).map { $0.repo.hasChanges && !$0.busy } ?? false }
      ) { model in
        if let place = model.gitPlace { GitCenter.shared.sheet = .commit(place) }
      },
      AppCommand(
        "git.pull", "Pull", symbol: "arrow.down.circle", menu: .thread, group: 40,
        isAvailable: { model in status(model).map { $0.repo.behind > 0 && $0.repo.ahead == 0 && !$0.busy } ?? false }
      ) { model in
        if let status = status(model) { GitCenter.shared.pull(at: status.place, repo: status.repo, model: model) }
      },
      AppCommand(
        "script.runPrimary", title: { model in
          Scripts.shared.context(model).flatMap { Scripts.shared.primary($0) }.map { "Run \($0.name)" } ?? "Run Script"
        }, symbol: "play", menu: .thread, group: 41,
        isAvailable: { model in Scripts.shared.context(model).flatMap { Scripts.shared.primary($0) } != nil }
      ) { model in
        guard let context = Scripts.shared.context(model), let script = Scripts.shared.primary(context) else { return }
        Task { await Scripts.shared.run(script, context, model: model) }
      },
    ]
  }

  private static func status(_ model: AppModel) -> (place: Place, repo: Repo, busy: Bool)? {
    guard let place = model.gitPlace, let repo = GitCenter.shared.watch.repo(at: place) else { return nil }
    return (place, repo, GitCenter.shared.activity(place.checkout).isBusy)
  }
}
