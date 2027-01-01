import O2Core
import SwiftUI
import T3Kit

/// The details card's row for the next Git step in the thread's folder.
struct ActionRow: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  var body: some View {
    if let place = model.gitPlace, model.project(thread.projectRef)?.isScratch != true {
      ActionControl(place: place, repo: GitCenter.shared.watch.repo(at: place), problem: GitCenter.shared.watch.problem)
        .onAppear { GitCenter.shared.rowsShown += 1 }
        .onDisappear { GitCenter.shared.rowsShown -= 1 }
    }
  }
}

/// The next step as a button, the other actions in a menu, and what is happening below.
struct ActionControl: View {
  @Environment(AppModel.self) private var model
  let place: Place
  let repo: Repo?
  var problem: String?

  private var center: GitCenter { .shared }

  var body: some View {
    let activity = center.activity(place.checkout)
    VStack(alignment: .leading, spacing: 2) {
      if let repo, !repo.isRepo {
        Button { center.initialize(at: place, model: model) } label: {
          Label("Initialize Git", systemImage: "plus.circle").frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(activity.isBusy)
      } else if let repo {
        steps(repo, busy: activity.isBusy)
      } else if let problem {
        Note(title: "Couldn’t read Git status", text: problem, isFailure: true)
      } else {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small).frame(width: 18)
          Text("Checking Git status…").foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
      }
      ActivityStatus(place: place, repo: repo, activity: activity)
    }
  }

  @ViewBuilder private func steps(_ repo: Repo, busy: Bool) -> some View {
    let step = NextStep.resolve(repo, busy: busy)
    HStack(spacing: 0) {
      Button { center.perform(step.kind, at: place, repo: repo, model: model) } label: {
        Label(step.title, systemImage: symbol(step.kind)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          .foregroundStyle(step.reason == nil ? .primary : .secondary)
      }
      .disabled(step.reason != nil)
      .help(step.reason ?? "")
      Menu {
        menu(repo, busy: busy)
      } label: {
        Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.secondary).frame(width: 14, height: 16)
      }
      .menuIndicator(.hidden).fixedSize()
      .accessibilityLabel("Git actions")
      .help("Git actions")
    }
    if !busy, let reason = step.reason {
      Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 34).padding(.trailing, 8).padding(.bottom, 2)
    }
  }

  @ViewBuilder private func menu(_ repo: Repo, busy: Bool) -> some View {
    ForEach(MenuAction.all(repo, busy: busy)) { item in
      Button {
        if item.id == .commit { center.sheet = .commit(place) } else { center.perform(item.kind, at: place, repo: repo, model: model) }
      } label: {
        Text(item.id == .commit ? "Commit…" : item.title)
        if let reason = item.reason { Text(reason) }
      }
      .disabled(item.reason != nil)
    }
    if !repo.hasPrimaryRemote {
      Button("Publish Repository…") { center.sheet = .publish(place) }.disabled(busy)
    }
    if repo.branch == nil {
      Divider()
      Text("Detached HEAD: create and check out a branch to enable push and \(repo.terms.long) actions.")
    } else if !repo.hasChanges && repo.behind > 0 && repo.ahead == 0 {
      Divider()
      Text("Behind upstream. Pull or rebase first.")
    }
    Divider()
    Button("Refresh Status") { center.refresh(at: place, model: model) }
  }

  private func symbol(_ kind: NextStep.Kind) -> String {
    switch kind {
    case .run(.commit): "checkmark.circle"
    case .run(.push), .run(.commitPush): "arrow.up.circle"
    case .run(.createPR), .run(.commitPushPR), .viewPR: "arrow.triangle.pull"
    case .pull: "arrow.down.circle"
    case .publish: "icloud.and.arrow.up"
    case .blocked: "checkmark.circle"
    }
  }
}

/// A short message under a row, with what can be done about it.
struct Note<Actions: View>: View {
  let title: String
  var text: String?
  var isFailure = false
  @ViewBuilder var actions: Actions

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Image(systemName: isFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
          .foregroundStyle(isFailure ? .red : .green).imageScale(.small)
        Text(title).fontWeight(.medium)
      }
      if let text {
        Text(text).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 10) { actions }.buttonStyle(.link)
    }
    .font(.callout)
    .padding(.horizontal, 8).padding(.vertical, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension Note where Actions == EmptyView {
  init(title: String, text: String? = nil, isFailure: Bool = false) {
    self.init(title: title, text: text, isFailure: isFailure) { EmptyView() }
  }
}

struct ActivityStatus: View {
  @Environment(AppModel.self) private var model
  let place: Place
  let repo: Repo?
  let activity: Activity

  var body: some View {
    if let progress = activity.progress {
      running(progress)
    } else if let failure = activity.failure {
      Note(title: failure.title, text: failure.summary, isFailure: true) {
        Button("Show Details") { GitCenter.shared.sheet = .output(place.checkout) }
        Button("Copy") { Clipboard.copy(failure.text) }
        Button("Dismiss") { activity.failure = nil }
      }
    } else if let done = activity.done {
      Note(title: done.title, text: done.detail) {
        switch done.next {
        case .open(let title, let url):
          Button(title) { if let url = URL(string: url) { model.open(link: url) } }
        case .run(let title, let action):
          if let repo { Button(title) { GitCenter.shared.perform(.run(action), at: place, repo: repo, model: model) } }
        case nil: EmptyView()
        }
      }
    }
  }

  private func running(_ progress: Progress) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small).frame(width: 18)
        Text(progress.label).lineLimit(1)
        Spacer(minLength: 4)
        TimelineView(.periodic(from: progress.since, by: 1)) { context in
          Text(Progress.elapsed(max(0, Int(context.date.timeIntervalSince(progress.since)))))
            .foregroundStyle(.secondary).monospacedDigit()
        }
        if activity.canCancel {
          Button("Cancel") { activity.cancel() }.buttonStyle(.link).help("Commits already made are kept")
        }
      }
      .contentShape(.rect)
      if let line = progress.line {
        Button { GitCenter.shared.sheet = .output(place.checkout) } label: {
          Text(line).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
        .buttonStyle(.plain).padding(.leading, 26).help("Show all output")
      }
    }
    .font(.callout)
    .padding(.horizontal, 8).padding(.vertical, 4)
  }
}

enum Clipboard {
  static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}
