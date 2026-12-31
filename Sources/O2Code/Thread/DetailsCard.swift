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
      Extensions.app.detailRows.filter { $0.section == section }.sorted { $0.order < $1.order }
    }.filter { !$0.isEmpty }
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(sections.indices, id: \.self) { index in
          if index > 0 { Divider().padding(.vertical, 5) }
          ForEach(sections[index]) { $0.view(thread) }
        }
      }
      .buttonStyle(CardButtonStyle()).menuStyle(.button)
      .labelStyle(CardLabelStyle())
      .padding(8)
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

struct MachineRow: View {
  @Environment(AppModel.self) private var model

  var body: some View { Label(model.server?.name ?? "", systemImage: "desktopcomputer").padding(.horizontal, 8).padding(.vertical, 5) }
}

struct EditorRow: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    let folder = model.folder
    let editors = model.server?.editors ?? []
    Menu {
      ForEach(editors, id: \.self) { editor in
        Button(Self.name(of: editor)) { if let folder { model.open(folder, in: editor) } }
      }
    } label: {
      Label("Open in Editor", systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity, alignment: .leading)
    }
    .disabled(folder == nil || editors.isEmpty || model.server?.isThisMac != true)
    .help(model.server?.isThisMac == true ? "" : "This thread’s files are on another machine")
  }

  static func name(of editor: String) -> String {
    ["vscode": "Visual Studio Code", "file-manager": "Finder", "cursor": "Cursor", "zed": "Zed", "xcode": "Xcode"][editor] ?? editor.capitalized
  }
}

struct ChangesRow: View {
  @Environment(AppModel.self) private var model

  var body: some View {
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
