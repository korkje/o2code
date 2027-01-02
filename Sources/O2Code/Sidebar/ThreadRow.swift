import O2Core
import SwiftUI
import T3Kit

struct ThreadRow: View {
  @Environment(AppModel.self) private var model
  @State private var isHovered = false
  let thread: ThreadSummary
  let shelf: ThreadSummary.Shelf
  let project: Project?
  let picture: ProjectPicture
  let agent: Agent?
  /// Named when the thread runs on another machine.
  let machine: String?
  let now: Date
  /// Inside its project's folder, one line is enough.
  var isInFolder = false
  /// Found by a search, in its title or in a message with these words.
  var isResult = false
  var snippet: String?
  /// Its place among the first nine, while ⌘ is held.
  var number: Int?

  private var choices: Choices { .shared }

  var body: some View {
    Group { if isInFolder || shelf.isQuiet && !isResult { oneLine } else { lines } }
    .lineLimit(1)
    .padding(.vertical, 4)
    .contentShape(.rect)
    .onHover { isHovered = $0 }
    .background(CardOnHover(isHovered: isHovered && model.dragged == nil && model.renaming == nil, prepare: { await Checkouts.shared.look(at: thread, model) }) {
      ThreadCard(
        thread: thread, project: project, picture: picture, agent: agent,
        earlierAgents: thread.earlierAgents.map { model.server(thread.serverId)?.agent($0)?.name ?? $0 }, machine: machine, terminals: terminals)
    })
    .accessibilityElement(children: model.renaming == thread.ref ? .contain : .combine)
  }

  private var oneLine: some View {
    HStack(spacing: isInFolder ? 5 : 8) {
      if !isInFolder { ProjectBadge(picture: picture).opacity(0.7) }
      if model.renaming == thread.ref { TitleField(thread: thread) } else { title }
      Spacer(minLength: 4)
      if hasDraft { DraftPen() }
      corner.font(.subheadline)
    }
    .padding(.leading, isInFolder ? 21 : 0)
  }

  /// The status or the time, and in its place what there is to do when the pointer is here.
  @ViewBuilder private var corner: some View {
    if let number { JumpNumber(number: number) } else if isHovered, model.renaming == nil { quickActions } else { status.labelStyle(TightLabelStyle()).frame(height: 14) }
  }

  private var hasDraft: Bool { model.destination != .thread(thread.ref) && model.hasUnsent(thread.ref) }
  private var terminals: Int { model.server(thread.serverId)?.runningTerminals[thread.id]?.count ?? 0 }

  private var title: some View {
    // Being selected does not change the weight, or the title would shift at every click.
    Text(thread.title).fontWeight(recedes ? .regular : .medium).opacity(thread.isRetitling ? 0.5 : recedes && !isSelected ? 0.75 : 1)
  }

  private var isSelected: Bool { model.picked.contains(thread.ref) || model.destination == .thread(thread.ref) }

  /// Rows that are busy, or read with nothing new, step back for those that want something.
  private var recedes: Bool {
    switch thread.rowStatus {
    case .working, .waiting: true
    case .ready: !thread.isUnread && !thread.hasWoken(at: now)
    default: false
    }
  }

  private var lines: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 5) {
        ProjectBadge(picture: picture)
        Text(project?.title ?? "Unknown project").foregroundStyle(.secondary)
        Spacer(minLength: 4)
        corner
      }
      .font(.subheadline)
      if model.renaming == thread.ref {
        TitleField(thread: thread)
      } else {
        HStack(spacing: 4) {
          title
          if !hasLastLine {
            Spacer(minLength: 4)
            marks.font(.subheadline).foregroundStyle(.secondary)
          }
        }
      }
      if hasLastLine { lastLine }
      if let snippet, !snippet.isEmpty { found(snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
    }
  }

  /// The words that were searched for stand out.
  private func found(_ snippet: String) -> Text {
    var text = AttributedString(snippet)
    if let range = text.range(of: model.search.trimmingCharacters(in: .whitespaces), options: [.caseInsensitive, .diacriticInsensitive]) {
      text[range].inlinePresentationIntent = .stronglyEmphasized
      text[range].foregroundColor = .primary
    }
    return Text(text)
  }

  /// Without anything to write on the last line, its marks stand beside the title.
  private var hasLastLine: Bool { choices.rowShowsBranch && thread.branch != nil || choices.rowShowsMachine && machine != nil || model.renaming == thread.ref }

  private var lastLine: some View {
    HStack(spacing: 4) {
      if choices.rowShowsBranch, let branch = thread.branch {
        Image(systemName: thread.worktree == nil ? "arrow.triangle.branch" : "folder.badge.gearshape").imageScale(.small)
        Text(branch).layoutPriority(1)
      }
      if choices.rowShowsMachine, let machine {
        Image(systemName: "desktopcomputer").imageScale(.small).padding(.leading, 4)
        Text(machine)
      }
      Spacer(minLength: 4)
      marks
    }
    .font(.subheadline).foregroundStyle(.secondary)
  }

  /// Settle and snooze at hand, where the time was.
  private var quickActions: some View {
    HStack(spacing: 0) {
      if hasDraft, let draft = model.unsent.first(where: { $0.place == .thread(thread.ref) }) {
        Button("Discard Draft", systemImage: "xmark") { model.discard(draft) }.help("Discard draft")
      }
      if shelf == .snoozed {
        Button("Wake", systemImage: "sun.max") { model.wake([thread.ref]) }.help("Wake")
      } else if thread.canSnooze, shelf != .settled {
        Menu("Snooze", systemImage: "clock") { SnoozeItems(refs: [thread.ref]) }
          .menuStyle(.button).menuIndicator(.hidden).help("Snooze")
      }
      if shelf == .snoozed {
        EmptyView()
      } else if thread.isSettled {
        Button("Move Back to Active", systemImage: "arrow.uturn.backward") { model.toggleSettled([thread.ref]) }.help("Move back to active")
      } else {
        Button("Settle", systemImage: "checkmark") { model.settle([thread.ref]) }.labelStyle(TightLabelStyle(showsTitle: !isInFolder)).help("Settle")
      }
    }
    .labelStyle(.iconOnly).buttonStyle(RowActionStyle())
    // The last one ends where the times and the marks below end. Its light goes a little further.
    .frame(height: 14).fixedSize().padding(.trailing, -RowActionStyle.inset)
  }

  @ViewBuilder private var marks: some View {
    if !shelf.isQuiet, hasDraft { DraftPen() }
    if choices.rowShowsActivity {
      if terminals > 0 {
        Button {
          model.destination = .thread(thread.ref)
          model.showsTerminal = true
        } label: { Image(systemName: "terminal").foregroundStyle(.teal).contentShape(.rect) }
          .buttonStyle(.plain).help(ThreadCard.terminals(terminals))
      }
      if thread.runningSubagents > 0 {
        HStack(spacing: 2) {
          Image(systemName: "person.2").imageScale(.small)
          Text(thread.runningSubagents, format: .number).monospacedDigit()
        }
        .help(thread.runningSubagents == 1 ? "1 subagent running" : "\(thread.runningSubagents) subagents running")
      }
    }
    if choices.rowShowsIssues, let issue = thread.issues.first {
      Button { if thread.issues.count == 1, let url = URL(string: issue.url) { model.destination = .thread(thread.ref); model.open(link: url) } else { open([]) } } label: {
        HStack(spacing: 2) {
          Image(systemName: "smallcircle.filled.circle").imageScale(.small)
          Text(thread.issues.count == 1 ? issue.key : "×\(thread.issues.count)")
        }
        .fixedSize().contentShape(.rect)
      }
      .buttonStyle(.plain).help(thread.issues.map { "\($0.key) \($0.title)" }.joined(separator: "\n"))
    }
    if choices.rowShowsPullRequest, !thread.pullRequests.isEmpty {
      Button { open(thread.pullRequests) } label: { PullRequestMark(requests: thread.pullRequests, isQuiet: shelf == .settled && !isHovered).contentShape(.rect) }.buttonStyle(.plain)
    }
    if choices.rowShowsAgent {
      AgentMark(driver: agent?.driver ?? thread.model?.agentId ?? "", name: agent?.name ?? thread.model?.agentId ?? "")
    }
  }

  /// One opens on the right. Several are in the thread's details.
  private func open(_ requests: [LinkedPullRequest]) {
    model.destination = .thread(thread.ref)
    if requests.count == 1, let url = URL(string: requests[0].url) { model.open(link: url) } else { model.detailsAreOpen = true }
  }

  @ViewBuilder private var status: some View {
    switch model.server(thread.serverId)?.status {
    case .offline: Label("Offline", systemImage: "wifi.slash").foregroundStyle(.secondary)
    default: ownStatus
    }
  }

  @ViewBuilder private var ownStatus: some View {
    switch thread.rowStatus {
    case .approval: Label("Approval", systemImage: "exclamationmark.shield").foregroundStyle(.orange)
    case .question where thread.needsAction: Label("Needs You", systemImage: "hand.raised").foregroundStyle(.orange)
    case .question: Label("Input", systemImage: "questionmark.bubble").foregroundStyle(.orange)
    case .plan: Label("Plan", systemImage: "list.clipboard").foregroundStyle(Color.softPurple)
    case .failed: Label("Failed", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
    case .limited: Label("Limited", systemImage: "gauge.with.dots.needle.100percent").foregroundStyle(.red)
    case .waiting: busy("Waiting", "hourglass", since: thread.waitingSince).foregroundStyle(.secondary)
    case .working:
      busy(thread.isPreparing ? "Setting Up" : thread.hasGoal ? "Goal" : "Working", "ellipsis", since: thread.workingSince).symbolEffect(.variableColor.iterative).foregroundStyle(.tint)
    case .ready where thread.hasWoken(at: now): Label("Woke", systemImage: "sun.max").foregroundStyle(.tint)
    case .ready where thread.isUnread: Label("Done", systemImage: "checkmark.circle").foregroundStyle(Color.softGreen)
    case .ready where shelf == .snoozed:
      Label(SnoozeChoice.remaining(until: thread.snoozedUntil ?? now, now: now), systemImage: "clock").foregroundStyle(.secondary).monospacedDigit()
    case .ready: Text(Self.age(from: shelf == .settled ? thread.settledAt ?? thread.activityAt : thread.activityAt, to: now)).foregroundStyle(.secondary).monospacedDigit()
    }
  }

  /// How long it has been going on, in seconds only through the first minute.
  private func busy(_ title: String, _ symbol: String, since start: Date?) -> some View {
    Label {
      if let start {
        TimelineView(Elapsed(start: start)) { Text("\(title) \(Elapsed.text(from: start, to: $0.date))").monospacedDigit() }
      } else { Text(title) }
    } icon: { Image(systemName: symbol) }
  }

  static func age(from date: Date, to now: Date) -> String {
    let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
    return switch minutes {
    case 0: "now"
    case ..<60: "\(minutes)m"
    case ..<1440: "\(minutes / 60)h"
    default: "\(minutes / 1440)d"
    }
  }
}

extension ThreadSummary.Shelf {
  /// Threads that are out of the way take one line.
  var isQuiet: Bool { self == .snoozed || self == .settled }
}

/// Ticks when the time in words changes: each second for a minute, then each minute.
struct Elapsed: TimelineSchedule {
  let start: Date

  static func text(from start: Date, to now: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(start)))
    return switch seconds {
    case ..<60: "\(seconds)s"
    case ..<3600: "\(seconds / 60)m"
    default: "\(seconds / 3600)h \(seconds / 60 % 60)m"
    }
  }

  func entries(from now: Date, mode: Mode) -> AnyIterator<Date> {
    let first = max(0, now.timeIntervalSince(start).rounded(.down))
    var next = first < 60 ? first : first - first.truncatingRemainder(dividingBy: 60)
    return AnyIterator {
      defer { next += next < 60 ? 1 : 60 }
      return start.addingTimeInterval(next)
    }
  }
}

/// The title as it is being edited, in its place in the row. It takes the keyboard by itself, with
/// everything selected, and gives it back when done.
struct TitleField: NSViewRepresentable {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  final class Field: NSTextField, NSTextFieldDelegate {
    var done: (String?) -> Void = { _ in }
    private weak var previous: NSResponder?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      previous = window.firstResponder
      window.makeFirstResponder(self)
    }

    func controlTextDidEndEditing(_ notification: Notification) { finish(stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      guard selector == #selector(cancelOperation) else { return false }
      finish(nil)
      return true
    }

    private func finish(_ title: String?) {
      let done = done
      self.done = { _ in }
      done(title)
      if let previous { window?.makeFirstResponder(previous) }
    }
  }

  func makeNSView(context: Context) -> Field {
    let field = Field(string: thread.title)
    field.delegate = field
    field.isBordered = false
    field.focusRingType = .none
    field.font = .preferredFont(forTextStyle: .body)
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.backgroundColor = .textBackgroundColor
    field.setAccessibilityLabel("Title")
    field.done = { [model, ref = thread.ref] title in
      if model.renaming == ref { model.renaming = nil }
      if let title { model.rename(ref, to: title) }
    }
    return field
  }

  func updateNSView(_ field: Field, context: Context) {}
}

struct TightLabelStyle: LabelStyle {
  var showsTitle = true

  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 4) {
      configuration.icon.imageScale(.small)
      if showsTitle { configuration.title }
    }
  }
}

/// Clear on a row in any state, and lit up under the pointer.
struct RowActionStyle: ButtonStyle {
  static let inset = 6.0
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.subheadline).foregroundStyle(.primary.opacity(isHovered ? 1 : 0.8))
      .padding(.horizontal, Self.inset).frame(height: 20)
      .background(.primary.opacity(configuration.isPressed ? 0.2 : isHovered ? 0.12 : 0), in: .rect(cornerRadius: 6))
      .contentShape(.rect).onHover { isHovered = $0 }
  }
}
