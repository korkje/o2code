import O2Core
import SwiftUI
import T3Kit

/// The card beside the transcript: where the thread runs and what it changed. Features add rows.
struct DetailsCard: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  /// A longer card scrolls.
  let maxHeight: Double
  /// Dropped down from the toolbar, where the popover is the card.
  var isDropped = false

  var body: some View {
    let folder = model.folder
    let sections = DetailRow.Section.allCases.map { section in
      Extensions.app.detailRows
        .filter { $0.section == section && $0.item.map(Choices.shared.shows) != false }
        .sorted { $0.order < $1.order }
    }.filter { !$0.isEmpty }
    ScrollView {
      CardStack {
        ForEach(sections.indices, id: \.self) { index in
          if index > 0 { Rectangle().fill(.separator).padding(.horizontal, 8).layoutValue(key: CardStack.Role.self, value: .line) }
          ForEach(sections[index]) { $0.view(thread) }
        }
        Menu { CardChoices() } label: {
          Label("Choose What to Show", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuIndicator(.hidden).layoutValue(key: CardStack.Role.self, value: .whenEmpty)
      }
      .buttonStyle(CardButtonStyle()).menuStyle(.button)
      .labelStyle(CardLabelStyle())
      .padding(8)
      .contentShape(.rect)
      .contextMenu { CardChoices() }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(maxHeight: max(100, maxHeight)).fixedSize(horizontal: false, vertical: true)
    .clipShape(.rect(cornerRadius: isDropped ? 0 : 16))
    .glassEffect(isDropped ? .identity : .regular, in: .rect(cornerRadius: 16))
    // A new connection needs a new subscription.
    .task(id: Followed(folder: folder, connection: model.server?.connection.map(ObjectIdentifier.init))) {
      if let folder { await model.followGit(in: folder) }
    }
  }

  private struct Followed: Hashable {
    var folder: String?
    var connection: ObjectIdentifier?
  }
}

/// Which rows the card has. Also in the settings.
struct CardChoices: View {
  var body: some View {
    let choices = Choices.shared
    Section("Show in Thread Details") {
      ForEach(CardItem.allCases) { item in
        Toggle(item.title, isOn: .init(get: { choices.shows(item) }, set: { choices.show(item, $0) }))
      }
    }
    Divider()
    Button("Reset to Default") { choices.resetCard() }.disabled(choices.hasDefaultCard)
  }
}

struct MachineRow: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  var body: some View {
    HStack(spacing: 6) {
      Label(model.server?.name ?? "", systemImage: model.server?.symbol ?? "desktopcomputer").lineLimit(1)
      Spacer(minLength: 4)
      // A repository has a row of its own for this.
      if !model.hasRepository(thread), let folder = model.folder {
        Image(systemName: "folder").help(folder).accessibilityLabel("Works in \(folder)")
          .contextMenu { Button("Copy Path") { model.copy(folder) } }
      }
    }
    .foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 5)
  }
}

/// The project's own folder, or the worktree the thread has to itself.
struct WorkspaceRow: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  var body: some View {
    if model.hasRepository(thread), let folder = model.folder {
      Label(
        thread.worktree.map { URL(filePath: $0).lastPathComponent } ?? "Local Checkout",
        systemImage: thread.worktree == nil ? "folder" : "folder.badge.gearshape"
      )
      .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 5)
      .contentShape(.rect).help(folder)
      .contextMenu { Button("Copy Path") { model.copy(folder) } }
    }
  }
}

/// Opens the folder in the editor used last, with the others in its menu.
struct EditorRow: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    if let folder = model.folder, let server = model.server, let editor = server.editor {
      HStack(spacing: 0) {
        Button { model.open(folder, in: editor) } label: {
          Label { Text("Open in \(Editors.name(editor))") } icon: { icon(editor) }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        if server.editors.count > 1 {
          Menu {
            ForEach(server.editors, id: \.self) { other in
              Button {
                Choices.shared.lastEditor = other
                model.open(folder, in: other)
              } label: {
                Label { Text(Editors.name(other)) } icon: { icon(other) }
              }
            }
          } label: {
            Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.secondary).frame(width: 14, height: 16)
          }
          .menuIndicator(.hidden).fixedSize()
          .accessibilityLabel("Choose editor").help("Choose another editor")
        }
      }
    }
  }

  @ViewBuilder private func icon(_ editor: String) -> some View {
    if let image = Editors.icon(editor) { Image(nsImage: image) } else { Image(systemName: "arrow.up.forward.app") }
  }
}

struct ChangesRow: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  var body: some View {
    if model.hasRepository(thread) { row }
  }

  private var row: some View {
    Button { model.show(.branchChanges) } label: {
      HStack(spacing: 6) {
        Label("Changes", systemImage: "plus.forwardslash.minus").fixedSize()
        if let base = model.git?.base { Text("vs \(base)").foregroundStyle(.secondary).lineLimit(1) }
        Spacer(minLength: 4)
        if let git = model.git, git.added + git.removed > 0 { Counts(added: git.added, removed: git.removed).fixedSize() }
      }
      .contentShape(.rect)
    }
    .disabled(model.git == nil)
  }
}
