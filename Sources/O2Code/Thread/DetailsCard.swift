import SwiftUI
import T3Kit

/// The card beside the transcript: where the thread runs and what it changed.
struct DetailsCard: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  var body: some View {
    let folder = model.folder
    VStack(alignment: .leading, spacing: 2) {
      Label(model.serverName, systemImage: "desktopcomputer").padding(.horizontal, 8).padding(.vertical, 5)
      Menu {
        ForEach(model.editors, id: \.self) { editor in
          Button(Self.editorName(editor)) { if let folder { model.open(folder, in: editor) } }
        }
      } label: {
        Label("Open in Editor", systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity, alignment: .leading)
      }
      .disabled(folder == nil || model.editors.isEmpty)
      row("Add Project Script", "plus", .scripts)
      Divider().padding(.vertical, 5)
      Label(model.git?.branch ?? thread.branch ?? "No branch", systemImage: "arrow.triangle.branch").lineLimit(1).padding(.horizontal, 8).padding(.vertical, 5)
      row("Commit, Push & PR", "arrow.up.circle", .commit)
      Button { model.showDiff(.branch) } label: {
        HStack(spacing: 6) {
          Label("Changes", systemImage: "plus.forwardslash.minus")
          if let base = model.git?.base { Text("vs \(base)").foregroundStyle(.secondary).lineLimit(1) }
          Spacer(minLength: 4)
          if let git = model.git { Counts(added: git.added, removed: git.removed) }
        }
        .contentShape(.rect)
      }
      .disabled(model.git == nil)
    }
    .buttonStyle(CardButtonStyle()).menuStyle(.button)
    .labelStyle(CardLabelStyle())
    .padding(8)
    .glassEffect(.regular, in: .rect(cornerRadius: 16))
    .task(id: folder) { if let folder { await model.followGit(in: folder) } }
  }

  private func row(_ title: String, _ symbol: String, _ feature: Feature) -> some View {
    Button { model.showNotBuilt(feature) } label: { Label(title, systemImage: symbol).frame(maxWidth: .infinity, alignment: .leading) }
  }

  static func editorName(_ id: String) -> String {
    ["vscode": "Visual Studio Code", "file-manager": "Finder", "cursor": "Cursor", "zed": "Zed", "xcode": "Xcode"][id] ?? id.capitalized
  }
}

struct Counts: View {
  let added: Int
  let removed: Int

  var body: some View {
    HStack(spacing: 5) {
      Text("+\(added)").foregroundStyle(.green)
      Text("−\(removed)").foregroundStyle(.red)
    }
    .font(.callout).monospacedDigit()
  }
}

private struct CardButtonStyle: ButtonStyle {
  @State private var isHovered = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.padding(.horizontal, 8).padding(.vertical, 5)
      .background(.primary.opacity(configuration.isPressed ? 0.12 : isHovered ? 0.07 : 0), in: .rect(cornerRadius: 8))
      .contentShape(.rect).onHover { isHovered = $0 }
  }
}

private struct CardLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 8) {
      configuration.icon.foregroundStyle(.secondary).frame(width: 18)
      configuration.title
    }
  }
}
