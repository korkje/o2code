import O2Core
import SwiftUI
import T3Kit

/// Picks what goes into a commit, with an optional message and what happens after it.
struct CommitSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let place: Place

  private enum Then: String { case nothing, push, pullRequest }

  /// Its own subscription, the one that lists files.
  @State private var watch = RepoWatch()
  @State private var message = ""
  @State private var excluded: Set<String> = []
  @State private var then = Then.nothing
  @State private var warning: Warning?

  private var repo: Repo? { watch.repo(at: place) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Commit Changes").font(.headline)
        Text("Review and confirm your commit. Leave the message blank to auto-generate one.")
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      .padding([.horizontal, .top], 20).padding(.bottom, 4)
      if let repo {
        form(repo)
      } else if let problem = watch.problem {
        ContentUnavailableView("Couldn’t Read Git Status", systemImage: "exclamationmark.triangle", description: Text(problem))
      } else {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      Divider()
      buttons.padding(16)
    }
    // As tall as a few files need, and no taller than a small screen has room for.
    .frame(width: 520, height: min(640, 440 + 30 * Double(repo?.files.count ?? 1) + (repo?.hasPrimaryRemote == true ? 60 : 0)))
    .task(id: Followed(place.checkout, model.server(place.checkout.server)?.connection)) {
      guard let connection = model.server(place.checkout.server)?.connection else { return }
      await watch.follow(connection, place.checkout, files: true)
    }
    .onAppear {
      if let draft = GitCenter.shared.commitDrafts[place.checkout] { (message, excluded) = (draft.message, draft.excluded) }
    }
    .onChange(of: message) { keep() }
    .onChange(of: excluded) { keep() }
    .warningAlert($warning) { dismiss() }
  }

  private func keep() { GitCenter.shared.commitDrafts[place.checkout] = (message, excluded) }

  private func selected(_ repo: Repo) -> [Repo.File] { repo.files.filter { !excluded.contains($0.path) } }

  private func form(_ repo: Repo) -> some View {
    let chosen = selected(repo)
    return Form {
      Section {
        LabeledContent("Folder") {
          Text((place.folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.head).textSelection(.enabled)
            .help(place.folder)
        }
        LabeledContent("Branch") {
          HStack(spacing: 6) {
            Text(repo.branch ?? "(detached HEAD)").lineLimit(1).truncationMode(.middle)
            if repo.isDefaultRef { Label("Default branch", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
          }
        }
      }
      Section {
        if repo.files.isEmpty {
          Text("No changes to commit.").foregroundStyle(.secondary)
        } else {
          ForEach(repo.files) { file in
            Toggle(isOn: included(file.path)) {
              HStack(spacing: 8) {
                Text(file.path).lineLimit(1).truncationMode(.middle).help(file.path)
                  .foregroundStyle(excluded.contains(file.path) ? .secondary : .primary)
                Spacer()
                if excluded.contains(file.path) {
                  Text("Excluded").foregroundStyle(.secondary)
                } else if file.added + file.removed > 0 {
                  Counts(added: file.added, removed: file.removed)
                }
                if let editor {
                  Button("Open \(file.path) in \(Editors.name(editor))", systemImage: "arrow.up.forward.app") { open(file.path, in: editor) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Open in \(Editors.name(editor))")
                }
              }
            }
            .toggleStyle(.checkbox)
            .contextMenu { if let editor { Button("Open in \(Editors.name(editor))") { open(file.path, in: editor) } } }
          }
        }
      } header: {
        HStack {
          Toggle(sources: repo.files.map { included($0.path) }, isOn: \.self) {
            Text(chosen.count == repo.files.count ? "All Files" : "\(chosen.count) of \(repo.files.count) Files")
          }
          .toggleStyle(.checkbox).disabled(repo.files.isEmpty)
          Spacer()
          let (added, removed) = (chosen.reduce(0) { $0 + $1.added }, chosen.reduce(0) { $0 + $1.removed })
          if added + removed > 0 { Counts(added: added, removed: removed) }
        }
      }
      Section("Commit message (optional)") {
        TextField("Commit message", text: $message, prompt: Text("Leave empty to auto-generate"), axis: .vertical)
          .labelsHidden().lineLimit(3...8)
      }
      if repo.hasPrimaryRemote {
        Section {
          Picker("After committing", selection: $then) {
            Text("Nothing").tag(Then.nothing)
            if repo.behind == 0 {
              Text("Push").tag(Then.push)
              if repo.pr?.isOpen != true { Text("Push and create a \(repo.terms.long)").tag(Then.pullRequest) }
            }
          }
        }
      }
    }
    .formStyle(.grouped)
  }

  /// The editor of this Mac, for looking at a file before it is committed.
  private var editor: String? {
    guard let server = model.server, server.isThisMac else { return nil }
    return server.editors.first { $0 != "file-manager" }
  }

  private func open(_ path: String, in editor: String) { model.open("\(place.folder)/\(path)", in: editor) }

  private func included(_ path: String) -> Binding<Bool> {
    Binding(get: { !excluded.contains(path) }, set: { if $0 { excluded.remove(path) } else { excluded.insert(path) } })
  }

  private var action: StackedAction {
    switch then {
    case .nothing: .commit
    case .push: .commitPush
    case .pullRequest: .commitPushPR
    }
  }

  private var confirmTitle: String {
    switch then {
    case .nothing: "Commit"
    case .push: "Commit & Push"
    case .pullRequest: "Commit, Push & Create \(repo?.terms.short ?? "PR")"
    }
  }

  private var buttons: some View {
    let ready = repo.map { !selected($0).isEmpty && !GitCenter.shared.activity(place.checkout).isBusy } ?? false
    return HStack {
      Button("Commit on New Branch") { commit(featureBranch: true) }
        .disabled(!ready)
        .help("Creates a feature branch and commits there")
      Spacer()
      Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
      Button(confirmTitle) { commit(featureBranch: false) }.keyboardShortcut(.defaultAction).disabled(!ready)
    }
  }

  private func commit(featureBranch: Bool) {
    guard let repo else { return }
    let chosen = selected(repo)
    let files = chosen.count == repo.files.count ? nil : chosen.map(\.path)
    warning = GitCenter.shared.run(
      action, at: place, repo: repo, model: model, message: message, files: files, featureBranch: featureBranch)
    if warning == nil { dismiss() }
  }
}

extension View {
  /// Asks before an action reaches the default branch.
  func warningAlert(_ warning: Binding<Warning?>, then: @escaping () -> Void = {}) -> some View {
    alert(
      warning.wrappedValue?.copy.title ?? "", isPresented: .init(get: { warning.wrappedValue != nil }, set: { if !$0 { warning.wrappedValue = nil } }),
      presenting: warning.wrappedValue
    ) { asked in
      Button(asked.copy.proceed) {
        asked.proceed()
        then()
      }
      .keyboardShortcut(.defaultAction)
      if asked.noFeatureReason == nil {
        Button("Check Out Feature Branch & Continue") {
          asked.onFeatureBranch()
          then()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { asked in
      Text([asked.copy.message, asked.noFeatureReason].compactMap(\.self).joined(separator: "\n\n"))
    }
  }
}

/// Everything a running or failed action has said, to read and copy.
struct OutputSheet: View {
  @Environment(\.dismiss) private var dismiss
  let checkout: Checkout

  var body: some View {
    let activity = GitCenter.shared.activity(checkout)
    let title = activity.failure?.title ?? activity.progress?.label ?? "Git Output"
    let text = activity.failure?.details ?? activity.progress?.log.joined(separator: "\n") ?? ""
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        if activity.progress != nil { ProgressView().controlSize(.small) }
        Text(title).font(.headline)
      }
      .padding(16)
      Divider()
      ScrollView {
        Text(text.isEmpty ? "Nothing to show." : text)
          .font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16)
      }
      .defaultScrollAnchor(activity.progress == nil ? .top : .bottom)
      Divider()
      HStack {
        Button("Copy") { Clipboard.copy(activity.failure?.text ?? text) }.disabled(text.isEmpty)
        Spacer()
        if activity.canCancel && activity.progress != nil { Button("Stop") { activity.cancel() } }
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(width: 600, height: 380)
  }
}
