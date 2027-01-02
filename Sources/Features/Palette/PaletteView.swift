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
      if palette.step != .thread {
        palette.close()
        palette.push(.thread)
      }
    }
  }
}

struct PaletteView: View {
  @Environment(AppModel.self) private var model
  @Bindable var palette: Palette

  private struct Asked: Hashable { var term: String; var mode: Palette.Mode?; var onlyCommands: Bool; var folder: String?; var steps: Int }

  var body: some View {
    let groups = palette.groups(model)
    let choices = groups.flatMap(\.choices)
    let selected = choices.first { $0.id == palette.selected } ?? choices.first
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        if let step = palette.step {
          Button(action: palette.back) {
            Label(step.title, systemImage: "chevron.left").font(.callout.weight(.medium)).labelStyle(.titleAndIcon)
          }
          .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small).help("Back")
        } else {
          Image(systemName: palette.mode == .files ? "doc.text.magnifyingglass" : "magnifyingglass").foregroundStyle(.secondary)
        }
        QueryField(
          text: $palette.query, prompt: prompt,
          move: { step in
            guard let index = choices.firstIndex(where: { $0.id == selected?.id }) else { return }
            palette.selected = choices[(index + step + choices.count) % choices.count].id
          },
          submit: { if let selected { run(selected) } },
          submitAll: { if let choice = choices.first(where: \.isSubmit) ?? selected { run(choice) } },
          back: { palette.step == nil ? false : { palette.back(); return true }() }, cancel: palette.close)
        if palette.isSearching || palette.isBusy { ProgressView().controlSize(.small) }
      }
      .font(.title2).padding(.horizontal, 18).padding(.vertical, 14)
      if case .cloning = palette.step, let clone = palette.clone {
        Divider()
        VStack(spacing: 8) {
          if !clone.failed { ProgressView(value: clone.percent.map { min($0, 100) / 100 }) }
          Text(clone.text).foregroundStyle(.secondary).textSelection(.enabled)
          if !clone.failed { Text("Closing this does not stop the clone.").font(.callout).foregroundStyle(.tertiary) }
        }
        .padding(20)
      }
      if !choices.isEmpty {
        Divider()
        list(groups, selected?.id)
      }
      if let message, choices.isEmpty || palette.problem != nil {
        Divider()
        Text(message).foregroundStyle(.secondary).textSelection(.enabled).padding(20)
      }
      if let step = palette.step { foot(step) }
    }
    .frame(maxWidth: 640)
    .glassEffect(.regular, in: .rect(cornerRadius: 22))
    .task(id: Asked(
      // A folder step asks again only when the folder changes, not with each letter of a name.
      term: palette.step?.browses == true ? Paths.directory(palette.query) : palette.step == nil ? palette.term : "",
      mode: palette.mode, onlyCommands: palette.onlyCommands, folder: model.folder, steps: palette.steps.count)
    ) { await palette.search(model) }
  }

  private var prompt: String {
    if let step = palette.step { return step.prompt }
    if palette.mode == .everything { return "Search threads, commands and projects" }
    return model.folder == nil ? "Open a thread to search its files" : "Open a file"
  }

  private var message: String? {
    if let problem = palette.problem { return problem }
    if palette.isSearching || palette.isBusy { return nil }
    if let step = palette.step {
      switch step {
      case .thread, .machine, .source: return palette.term.isEmpty ? nil : "Nothing found"
      default: return nil
      }
    }
    if palette.mode == .files, model.folder == nil { return "Files belong to a project. Open one of its threads first." }
    return palette.term.isEmpty ? nil : "Nothing found"
  }

  private func foot(_ step: Step) -> some View {
    VStack(spacing: 0) {
      Divider()
      HStack(spacing: 16) {
        if !step.action.isEmpty {
          Text("↑↓ Navigate")
          Text("↩ \(step.action)")
        }
        if step.browses { Text("⌘↩ Confirm") }
        Text("⌫ Back")
        Spacer()
        Text("esc Close")
      }
      .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 18).padding(.vertical, 8)
    }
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
          case .icon(let icon): ProjectBadge(picture: .icon(icon))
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
    if !choice.keepsOpen { palette.close() }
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
  let submitAll: () -> Void
  /// Goes a step back, if there is one.
  let back: () -> Bool
  let cancel: () -> Void

  final class Field: NSTextField {
    private weak var before: NSResponder?
    var submitAll: () -> Void = {}

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      guard currentEditor() != nil, event.keyCode == 36, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else {
        return super.performKeyEquivalent(with: event)
      }
      submitAll()
      return true
    }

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
      case #selector(NSResponder.deleteBackward) where textView.string.isEmpty: return view.back()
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
    field.submitAll = submitAll
    if field.stringValue != text {
      field.stringValue = text
      // A path set by a choice is typed on at its end.
      field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }
    field.placeholderString = prompt
  }
}
