import O2Core
import SwiftUI
import T3Kit

/// Takes a thread to another project on its machine, as in T3.
struct MoveToProjectSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let relocation: Relocation
  @State private var search = ""
  @State private var choice: Relocation.Target?
  @State private var isMoving = false
  @State private var problem: String?

  var body: some View {
    let thread = model.thread(relocation.thread)
    let current = model.project(thread?.projectRef)
    let projects = model.projectsToMove(relocation.thread).filter {
      search.isEmpty || $0.title.localizedStandardContains(search) || $0.path.localizedStandardContains(search)
    }
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Move Thread to Project").font(.headline)
        Text("The conversation stays with the thread. Files stay in their current folder.").font(.callout).foregroundStyle(.secondary)
        if let folder = thread?.worktree ?? current?.path {
          Text("Current folder: \((folder as NSString).abbreviatingWithTildeInPath)").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(folder)
        }
      }
      SearchField("Search Projects", text: $search)
      List(selection: $choice) {
        ForEach(projects) { project in
          row(project.title, (project.path as NSString).abbreviatingWithTildeInPath) { ProjectBadge(picture: model.picture(of: project)) }.tag(Relocation.Target.project(project.id))
        }
        if search.isEmpty, current?.isScratch != true {
          row("No project", "An empty folder") { ProjectBadge(picture: .icon(.noProject)) }.tag(Relocation.Target.scratch)
        }
      }
      .clipShape(.rect(cornerRadius: 8)).frame(height: 240)
      .overlay { if projects.isEmpty, !search.isEmpty { Text("No matching projects.").foregroundStyle(.secondary) } }
      if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true) }
      HStack {
        if isMoving { ProgressView().controlSize(.small) }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Move Thread") { move() }.keyboardShortcut(.defaultAction).disabled(choice == nil)
      }
    }
    .disabled(isMoving)
    .padding(20).frame(width: 440)
    .onAppear { choice = relocation.target }
  }

  private func row(_ title: String, _ detail: String, @ViewBuilder icon: () -> some View) -> some View {
    HStack(spacing: 8) {
      icon()
      VStack(alignment: .leading, spacing: 1) {
        Text(title)
        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      }
    }
    .padding(.vertical, 2).accessibilityElement(children: .combine)
  }

  private func move() {
    guard let choice else { return }
    isMoving = true
    Task {
      problem = await model.relocate(relocation.thread, to: choice)
      isMoving = false
      if problem == nil { dismiss() }
    }
  }
}

/// A group's name and picture.
struct GroupSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let group: ThreadGroup
  @State private var name: String
  @State private var kind: Kind
  @State private var letters: String
  @State private var symbol: String
  @State private var emoji: String
  @State private var tint: ProjectIcon.Tint

  private enum Kind: String, CaseIterable { case none = "None", letters = "Letters", symbol = "Symbol", emoji = "Emoji" }

  init(group: ThreadGroup) {
    self.group = group
    _name = State(initialValue: group.name)
    var (kind, letters, symbol, emoji, tint) = (Kind.none, String(group.name.prefix(1)).uppercased(), "folder", "📁", ProjectIcon.Tint.blue)
    switch group.icon {
    case .monogram(let text, let color): (kind, letters, tint) = (.letters, text, color)
    case .lucide(let name, let color): (kind, symbol, tint) = (.symbol, name, color)
    case .emoji(let text): (kind, emoji) = (.emoji, text)
    case nil: break
    }
    _kind = State(initialValue: kind)
    _letters = State(initialValue: letters)
    _symbol = State(initialValue: symbol)
    _emoji = State(initialValue: emoji)
    _tint = State(initialValue: tint)
  }

  private var icon: ProjectIcon? {
    switch kind {
    case .none: nil
    case .letters: .monogram(letters, tint)
    case .symbol: .lucide(symbol, tint)
    case .emoji: .emoji(emoji)
    }
  }

  /// T3 takes one or two letters, and one emoji.
  private var isValid: Bool {
    switch kind {
    case .none, .symbol: true
    case .letters: (1...2).contains(letters.count) && !letters.contains(where: \.isWhitespace)
    case .emoji: emoji.count == 1 && !emoji.allSatisfy(\.isWhitespace)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Edit Group").font(.headline)
      HStack(spacing: 8) {
        if let icon, isValid { ProjectBadge(picture: .icon(icon)) }
        TextField("Name", text: $name).textFieldStyle(.roundedBorder)
      }
      Picker("Icon", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented)
      switch kind {
      case .none: EmptyView()
      case .letters: LabeledContent("Letters") { TextField("Letters", text: $letters).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 60) }
      case .emoji: LabeledContent("Emoji") { TextField("Emoji", text: $emoji).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 60) }
      case .symbol: symbols
      }
      if kind == .letters || kind == .symbol { colors }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") {
          model.edit(group, name: name, icon: icon)
          dismiss()
        }
        .keyboardShortcut(.defaultAction).disabled(!isValid || name.allSatisfy(\.isWhitespace))
      }
    }
    .padding(20).frame(width: 360)
  }

  private var symbols: some View {
    let names = IconSet.projectSymbols.contains(symbol) ? IconSet.projectSymbols : [symbol] + IconSet.projectSymbols
    return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 9), spacing: 4) {
      ForEach(names, id: \.self) { name in
        Button { symbol = name } label: {
          ProjectBadge(picture: .icon(.lucide(name, tint))).frame(width: 28, height: 28)
            .background(.primary.opacity(symbol == name ? 0.14 : 0), in: .rect(cornerRadius: 6)).contentShape(.rect)
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(symbol == name ? .isSelected : [])
      }
    }
  }

  private var colors: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 9), spacing: 6) {
      ForEach(ProjectIcon.Tint.allCases, id: \.self) { color in
        Button { tint = color } label: {
          Circle().fill(color.color).frame(width: 16, height: 16).padding(3)
            .overlay { if tint == color { Circle().strokeBorder(.primary.opacity(0.6), lineWidth: 1.5) } }.contentShape(.circle)
        }
        .buttonStyle(.plain).help(color.rawValue.capitalized).accessibilityLabel(color.rawValue)
        .accessibilityAddTraits(tint == color ? .isSelected : [])
      }
    }
  }
}
