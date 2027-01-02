import AppKit
import O2Core
import SwiftUI
import T3Kit

/// The repository whose people `@` completes and whose issues and pull requests `#` does.
struct MentionScope {
  var connection: Connection?
  var project: String
  var support: Mentions.Support
}

extension Review {
  /// Nil on hosts that complete nothing, so no sigil opens a list that cannot fill.
  var mentions: MentionScope? {
    let support = Mentions.Support(capabilities: permissions.host)
    return support.isEmpty ? nil : MentionScope(connection: connection, project: ref.project, support: support)
  }
}

/// Markdown written with a preview beside it, completing people and references (T3's
/// PullRequestMarkdownEditor). ⌘↩ and Esc count only in the field the keyboard is in.
struct MarkdownField: View {
  @Environment(Review.self) private var review
  let label: String
  @Binding var text: String
  /// Of the field; the preview takes it too.
  var height: CGFloat
  /// Whether the keyboard is here.
  @Binding var typing: Bool
  var editable = true
  /// Whether a long preview scrolls inside the field's room rather than growing it.
  var fixed = false
  let submit: () -> Void
  let cancel: () -> Void
  @State private var preview = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Picker("Markdown editor mode", selection: $preview) {
        Text("Write").tag(false)
        Text("Preview").tag(true)
      }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small).disabled(!editable)
        .onReceive(NotificationCenter.default.publisher(for: .requestErrand)) { event in
          // A studio run can't press the control.
          if event.object as? String == "preview" { preview.toggle() }
        }
      ZStack(alignment: .topLeading) {
        // Stays while previewing, so the caret, undo and the keyboard stay with it.
        MarkdownEditor(text: $text, typing: $typing, label: label, scope: review.mentions, editable: editable, preview: preview,
                       height: height, submit: submit, cancel: cancel)
          .opacity(preview ? 0 : 1).allowsHitTesting(!preview).accessibilityHidden(preview)
        if preview {
          if fixed { ScrollView { rendered } } else { rendered.frame(minHeight: height, alignment: .top) }
        }
      }
      .background(.background, in: .rect(cornerRadius: 6))
      .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
    }.onExitCommand(perform: cancel)
  }

  @ViewBuilder private var rendered: some View {
    Group {
      if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Text("Nothing to preview.").foregroundStyle(.secondary) }
      else { RemarkText(source: text) }
    }.padding(10).frame(maxWidth: .infinity, alignment: .topLeading)
  }
}

struct MarkdownEditor: NSViewRepresentable {
  @Binding var text: String
  @Binding var typing: Bool
  let label: String
  let scope: MentionScope?
  let editable: Bool
  let preview: Bool
  let height: CGFloat
  let submit: () -> Void
  let cancel: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let field = MarkdownTextView(usingTextLayoutManager: false)
    field.delegate = context.coordinator
    field.isRichText = false
    field.allowsUndo = true
    field.drawsBackground = false
    field.font = .systemFont(ofSize: NSFont.systemFontSize)
    field.textColor = .textColor
    field.insertionPointColor = .textColor
    field.isAutomaticQuoteSubstitutionEnabled = false
    field.isAutomaticDashSubstitutionEnabled = false
    field.textContainerInset = NSSize(width: 3, height: 7)
    field.isVerticallyResizable = true
    field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    field.autoresizingMask = .width
    let scroll = NSScrollView()
    scroll.documentView = field
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.parent = self
    guard let field = scroll.documentView as? MarkdownTextView else { return }
    field.submit = submit
    field.cancel = cancel
    field.focused = { typing = $0 }
    field.suggester.scope = preview ? nil : scope
    field.isEditable = editable && !preview
    field.setAccessibilityLabel(label)
    if preview { field.suggester.close() }
    if !field.hasMarkedText() && field.string != text {
      context.coordinator.loading = true
      defer { context.coordinator.loading = false }
      field.string = text
      field.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
      // Text that was set from outside makes the ranges of earlier steps wrong.
      context.coordinator.undo.removeAllActions()
      field.suggester.close()
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 300
    let tall = proposal.height.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? height
    return CGSize(width: width, height: tall)
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: MarkdownEditor
    var loading = false
    let undo = UndoManager()
    init(_ parent: MarkdownEditor) { self.parent = parent }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func textDidChange(_ notification: Notification) {
      guard let field = notification.object as? MarkdownTextView else { return }
      parent.text = field.string
      // New words open a list that Esc had closed.
      field.suggester.dismissed = nil
      field.look()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      if !loading { (notification.object as? MarkdownTextView)?.look() }
    }

    func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard let field = textView as? MarkdownTextView, !field.hasMarkedText() else { return false }
      return field.handle(command)
    }
  }
}

final class MarkdownTextView: NSTextView, NSPopoverDelegate {
  var submit: () -> Void = {}
  var cancel: () -> Void = {}
  var focused: (Bool) -> Void = { _ in }
  let suggester = Suggester()
  private let popover = NSPopover()
  private var closing = false
  private var choosing = false

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    suggester.changed = { [weak self] in self?.present() }
    suggester.choose = { [weak self] in self?.choose($0) }
    if let window { Task { window.makeFirstResponder(self) } } else { suggester.close() }
  }

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    Task { focused(true) }
    return true
  }

  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    suggester.close()
    Task { focused(false) }
    return true
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if window?.firstResponder === self && sends(event) { return true }
    return super.performKeyEquivalent(with: event)
  }

  override func keyDown(with event: NSEvent) {
    if !sends(event) { super.keyDown(with: event) }
  }

  private func sends(_ event: NSEvent) -> Bool {
    guard !hasMarkedText(), [36, 76].contains(event.keyCode),
      event.modifierFlags.intersection([.shift, .command, .option, .control]) == .command else { return false }
    if !event.isARepeat { submit() }
    return true
  }

  /// Keys the list takes while it is open, and Esc, which closes it before it cancels.
  func handle(_ command: Selector) -> Bool {
    if command == #selector(NSResponder.cancelOperation(_:)) {
      if let trigger = suggester.trigger {
        suggester.dismissed = trigger.range.location
        suggester.close()
      } else {
        cancel()
      }
      return true
    }
    let count = suggester.items.count
    guard suggester.trigger != nil, count > 0 else { return false }
    let modified = NSApp.currentEvent.map { $0.type == .keyDown && !$0.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty } == true
    switch command {
    case #selector(NSResponder.moveDown(_:)) where !modified: suggester.step(1)
    case #selector(NSResponder.moveUp(_:)) where !modified: suggester.step(-1)
    case #selector(NSResponder.insertNewline(_:)) where !modified, #selector(NSResponder.insertTab(_:)) where !modified:
      choose(suggester.selected)
    default: return false
    }
    return true
  }

  private func current() -> Mentions.Trigger? {
    guard let scope = suggester.scope, isEditable, !hasMarkedText(), window?.firstResponder === self, selectedRange().length == 0 else { return nil }
    return Mentions.detect(string as NSString, at: selectedRange().location, support: scope.support)
  }

  /// Opens, updates or closes the list for what is at the caret.
  func look() {
    if !choosing { suggester.type(current()) }
  }

  func choose(_ index: Int) {
    guard let trigger = current(), trigger == suggester.trigger, suggester.items.indices.contains(index) else { return }
    let next = Mentions.insert(suggester.items[index].token, into: string as NSString, at: trigger)
    choosing = true
    insertText(next.text, replacementRange: next.range)
    setSelectedRange(NSRange(location: next.cursor, length: 0))
    choosing = false
    if next.stillTriggers { suggester.dismissed = trigger.range.location }
    window?.makeFirstResponder(self)
    look()
  }

  private func present() {
    guard let trigger = suggester.trigger, let window else {
      guard popover.isShown else { return }
      closing = true
      popover.close()
      closing = false
      return
    }
    if popover.contentViewController == nil {
      popover.behavior = .semitransient
      popover.animates = false
      popover.delegate = self
      popover.contentViewController = NSHostingController(rootView: SuggestionList(suggester: suggester))
    }
    popover.contentSize = SuggestionList.size(suggester.items.count, mention: trigger.isMention)
    if !popover.isShown {
      let caret = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
      var place = convert(window.convertFromScreen(caret), from: nil)
      place.size.width = max(1, place.width)
      popover.show(relativeTo: place, of: self, preferredEdge: .maxY)
      window.makeFirstResponder(self)
    }
  }

  /// Closed by a click elsewhere, which counts as Esc.
  func popoverDidClose(_ notification: Notification) {
    guard !closing, let trigger = suggester.trigger else { return }
    suggester.dismissed = trigger.range.location
    suggester.close()
  }

  /// What a studio run sees of the list.
  var studio: String {
    guard suggester.trigger != nil else { return "no list" }
    return suggester.items.isEmpty ? suggester.status
      : suggester.items.enumerated().map { ($0.offset == suggester.selected ? "> " : "") + $0.element.token }.joined(separator: ", ")
  }
}

/// What is being suggested, read from the host once typing pauses.
@Observable final class Suggester {
  private(set) var trigger: Mentions.Trigger?
  private(set) var items = [Mentions.Suggestion]()
  private(set) var selected = 0
  private(set) var status = ""
  @ObservationIgnored var scope: MentionScope?
  /// Where the word began whose list Esc closed.
  @ObservationIgnored var dismissed: Int?
  @ObservationIgnored var changed: () -> Void = {}
  @ObservationIgnored var choose: (Int) -> Void = { _ in }
  @ObservationIgnored private var settled: String?
  @ObservationIgnored private var answers = [String: JSON]()
  /// The last answer for a sigil, which stays while the next one is on its way.
  @ObservationIgnored private var latest = [String: JSON]()
  @ObservationIgnored private var asking = Set<String>()
  @ObservationIgnored private var failed = Set<String>()
  @ObservationIgnored private var pause: Task<Void, Never>?

  func type(_ next: Mentions.Trigger?) {
    guard let next, next.range.location != dismissed else { return close() }
    guard next != trigger else { return }
    if next.query != trigger?.query || next.sigil != trigger?.sigil { selected = 0 }
    trigger = next
    ask(next)
    pause?.cancel()
    pause = Task {
      try? await Task.sleep(for: Mentions.debounce)
      guard !Task.isCancelled, let trigger else { return }
      settled = Mentions.key(trigger)
      ask(trigger)
      refresh()
    }
    refresh()
  }

  func close() {
    pause?.cancel()
    settled = nil
    guard trigger != nil else { return }
    trigger = nil
    items = []
    changed()
  }

  func step(_ by: Int) {
    guard !items.isEmpty else { return }
    select((selected + by + items.count) % items.count)
    announce()
  }

  func select(_ index: Int) { selected = index }

  private func name(_ trigger: Mentions.Trigger) -> String { trigger.sigil + (Mentions.search(trigger, settled: settled) ?? "") }

  private func ask(_ trigger: Mentions.Trigger) {
    let name = name(trigger)
    guard let scope, answers[name] == nil, !asking.contains(name) else { return }
    guard let connection = scope.connection else { failed.insert(name); return }
    let input = (["kind": trigger.isMention ? "authors" : "references", "projectId": JSON(scope.project)] as JSON)
      .adding(["sigil": trigger.isMention ? .null : JSON(trigger.sigil), "query": JSON(Mentions.search(trigger, settled: settled))])
    asking.insert(name)
    failed.remove(name)
    Task {
      do {
        let result = try await PullRequestsFeature.read("filterOptions", input, from: connection)
        answers[name] = result
        latest[trigger.sigil] = result
      } catch { failed.insert(name) }
      asking.remove(name)
      refresh()
    }
  }

  private func refresh() {
    guard let trigger else { return }
    let name = name(trigger)
    let found = Mentions.suggestions(trigger, from: answers[name] ?? latest[trigger.sigil])
    let first = items.isEmpty && !found.isEmpty
    items = found
    selected = min(selected, max(0, items.count - 1))
    status = if asking.contains(name) || settled != Mentions.key(trigger) {
      trigger.isMention ? "Searching users…" : "Searching…"
    } else if failed.contains(name) {
      trigger.isMention ? "Couldn’t search users on the host" : "Couldn’t search the host"
    } else {
      trigger.isMention ? "No matching users" : "No matching issues or change requests"
    }
    changed()
    if first { announce() }
  }

  /// The keyboard stays in the text, so VoiceOver is told what is picked out.
  private func announce() {
    guard items.indices.contains(selected) else { return }
    let item = items[selected]
    AccessibilityNotification.Announcement("\(item.token) \(item.detail), \(selected + 1) of \(items.count)").post()
  }
}

struct SuggestionList: View {
  let suggester: Suggester

  static func size(_ count: Int, mention: Bool) -> NSSize {
    NSSize(width: mention ? 280 : 420, height: CGFloat(max(1, min(count, Mentions.limit))) * 29 + 11)
  }

  var body: some View {
    let mention = suggester.trigger?.isMention != false
    VStack(alignment: .leading, spacing: 1) {
      if suggester.items.isEmpty {
        Text(suggester.status).font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 8).frame(height: 28)
      }
      ForEach(Array(suggester.items.enumerated()), id: \.element.id) { index, item in
        Button { suggester.choose(index) } label: {
          HStack(spacing: 8) {
            icon(item).frame(width: 16)
            Text(item.token).fontWeight(.medium).monospacedDigit().fixedSize()
            Text(item.detail).foregroundStyle(.secondary).truncationMode(.tail)
            Spacer(minLength: 0)
          }
          .lineLimit(1).padding(.horizontal, 8).frame(height: 28).contentShape(.rect)
          .background(suggester.selected == index ? AnyShapeStyle(.selection) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { if $0 { suggester.select(index) } }
        .accessibilityAddTraits(index == suggester.selected ? .isSelected : [])
      }
    }
    .padding(5)
    .frame(width: Self.size(suggester.items.count, mention: mention).width, alignment: .topLeading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(mention ? "Mention a user" : "Reference an issue or change request")
  }

  @ViewBuilder private func icon(_ item: Mentions.Suggestion) -> some View {
    switch (item.kind, item.state) {
    case ("issue", "open"): Image(systemName: "smallcircle.filled.circle").foregroundStyle(Color.softGreen).accessibilityLabel("Open issue")
    case ("issue", _): Image(systemName: "checkmark.circle").foregroundStyle(Color.softPurple).accessibilityLabel("Closed issue")
    case ("change-request", "merged"): Image(systemName: "arrow.triangle.merge").foregroundStyle(Color.softPurple).accessibilityLabel("Merged")
    case ("change-request", "closed"): Image(systemName: "xmark.circle").foregroundStyle(Color.softRed).accessibilityLabel("Closed")
    case ("change-request", _): Image(systemName: "arrow.triangle.pull").foregroundStyle(Color.softGreen).accessibilityLabel("Open")
    default: Image(systemName: "person.crop.circle").foregroundStyle(.secondary).accessibilityHidden(true)
    }
  }
}
