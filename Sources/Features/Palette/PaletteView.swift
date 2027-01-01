import O2Core
import SwiftUI

/// The palette floats over the window, like Spotlight over the desktop.
struct PaletteOverlay: View {
  @Environment(AppModel.self) private var model
  private let palette = Palette.shared

  var body: some View {
    SwiftUI.Group {
    if palette.mode != nil {
      ZStack(alignment: .top) {
        Color.black.opacity(0.001).contentShape(.rect).onTapGesture { palette.close() }.accessibilityHidden(true)
        PaletteView(palette: palette).padding(.top, 90).padding(.horizontal, 40)
      }
      .ignoresSafeArea()
    }
    }
    .onChange(of: model.asksForProject) {
      guard model.asksForProject else { return }
      model.asksForProject = false
      if palette.mode != .projects { palette.toggle(.projects) }
    }
  }
}

struct PaletteView: View {
  @Environment(AppModel.self) private var model
  @Bindable var palette: Palette

  private struct Asked: Hashable { var term: String; var mode: Palette.Mode?; var onlyCommands: Bool; var folder: String? }

  var body: some View {
    let groups = palette.groups(model)
    let choices = groups.flatMap(\.choices)
    let selected = choices.first { $0.id == palette.selected } ?? choices.first
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: palette.mode == .files ? "doc.text.magnifyingglass" : "magnifyingglass").foregroundStyle(.secondary)
        QueryField(
          text: $palette.query, prompt: prompt,
          move: { step in
            guard let index = choices.firstIndex(where: { $0.id == selected?.id }) else { return }
            palette.selected = choices[(index + step + choices.count) % choices.count].id
          },
          submit: { if let selected { run(selected) } }, cancel: palette.close)
        if palette.isSearching { ProgressView().controlSize(.small) }
      }
      .font(.title2).padding(.horizontal, 18).padding(.vertical, 14)
      if !choices.isEmpty {
        Divider()
        list(groups, selected?.id)
      } else if let message {
        Divider()
        Text(message).foregroundStyle(.secondary).padding(20)
      }
    }
    .frame(maxWidth: 640)
    .glassEffect(.regular, in: .rect(cornerRadius: 22))
    .task(id: Asked(term: palette.term, mode: palette.mode, onlyCommands: palette.onlyCommands, folder: model.folder)) { await palette.search(model) }
  }

  private var prompt: String {
    if palette.mode == .projects { return "Start a thread in…" }
    if palette.mode == .everything { return "Search threads, commands and projects" }
    return model.folder == nil ? "Open a thread to search its files" : "Open a file"
  }

  private var message: String? {
    if let problem = palette.problem { return problem }
    if palette.isSearching { return nil }
    if palette.mode == .files, model.folder == nil { return "Files belong to a project. Open one of its threads first." }
    return palette.term.isEmpty ? nil : "Nothing found"
  }

  private func list(_ groups: [Group], _ selected: Choice.ID?) -> some View {
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 1) {
          ForEach(groups) { group in
            if !group.title.isEmpty { Text(group.title).font(.callout.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 3)
              .accessibilityAddTraits(.isHeader) } else { Divider().padding(.vertical, 6) }
            ForEach(group.choices) { choice in row(choice, choice.id == selected).id(choice.id) }
          }
        }
        .padding(.horizontal, 8).padding(.bottom, 8)
      }
      .frame(maxHeight: 420).fixedSize(horizontal: false, vertical: true)
      .onChange(of: selected) { _, id in reader.scrollTo(id) }
    }
  }

  private func row(_ choice: Choice, _ isSelected: Bool) -> some View {
    Button { run(choice) } label: {
      HStack(spacing: 10) {
        SwiftUI.Group {
          switch choice.mark {
          case .symbol(let name): Image(systemName: name).foregroundStyle(.secondary)
          case .project(let project): ProjectBadge(picture: model.picture(of: project))
          }
        }
        .frame(width: 20)
        Text(choice.title).lineLimit(1).layoutPriority(1)
        Text(choice.detail).foregroundStyle(.secondary).lineLimit(1)
        Spacer(minLength: 8)
        Text(choice.shortcut).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 10).padding(.vertical, 7)
      .background(.primary.opacity(isSelected ? 0.1 : 0), in: .rect(cornerRadius: 9))
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  private func run(_ choice: Choice) {
    palette.close()
    choice.run(model)
  }
}

/// A plain text field that takes the keyboard at once, gives it back afterwards, and leaves the
/// arrows to the list.
private struct QueryField: NSViewRepresentable {
  @Binding var text: String
  let prompt: String
  let move: (Int) -> Void
  let submit: () -> Void
  let cancel: () -> Void

  final class Field: NSTextField {
    private weak var before: NSResponder?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      before = window.firstResponder
      window.makeFirstResponder(self)
    }

    override func viewWillMove(toWindow next: NSWindow?) {
      super.viewWillMove(toWindow: next)
      // Only if nothing else took the keyboard, such as what was opened.
      if next == nil, let window, currentEditor() != nil, let before = before as? NSView, before.window === window { window.makeFirstResponder(before) }
    }
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var view: QueryField
    init(_ view: QueryField) { self.view = view }

    func controlTextDidChange(_ note: Notification) { view.text = (note.object as? NSTextField)?.stringValue ?? "" }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      switch command {
      case #selector(NSResponder.moveDown), #selector(NSResponder.insertTab): view.move(1)
      case #selector(NSResponder.moveUp), #selector(NSResponder.insertBacktab): view.move(-1)
      case #selector(NSResponder.insertNewline): view.submit()
      case #selector(NSResponder.cancelOperation): view.cancel()
      default: return false
      }
      return true
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> Field {
    let field = Field()
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: 18)
    field.delegate = context.coordinator
    field.cell?.isScrollable = true
    return field
  }

  func updateNSView(_ field: Field, context: Context) {
    context.coordinator.view = self
    if field.stringValue != text { field.stringValue = text }
    field.placeholderString = prompt
  }
}
