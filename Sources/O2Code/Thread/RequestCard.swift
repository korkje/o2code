import O2Core
import SwiftUI
import T3Kit

/// What the agent waits for, answered above the composer.
struct RequestCard: View {
  @Environment(AppModel.self) private var model
  let thread: Ref
  let request: PendingRequest
  let waiting: Int
  /// The subagent that asks, when that is not the thread being read.
  var asker: ThreadSummary?
  /// The keys 1 to 9 choose here.
  var takesKeys = false
  @State private var isAnswering = false
  @State private var explains = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let asker {
        Button { model.show(.thread(asker.id, title: asker.title)) } label: { Label(asker.title, systemImage: "person.2.wave.2").lineLimit(1) }
          .buttonStyle(.link).font(.callout).help("Open the subagent beside this thread")
      }
      switch request.kind {
      case .approval(let approval): form(approval)
      case .questions(let questions):
        QuestionForm(questions: questions, draft: .of(request), canDismiss: request.canDismiss, takesKeys: takesKeys && !isAnswering) {
          answer(.answer(threadId: thread.id, requestId: request.id, answers: $0))
        } dismiss: {
          answer(.dismiss(threadId: thread.id, requestId: request.id))
        }
      }
      if isOutOfReach {
        Label("The agent that asked is gone. Stop the thread or send a message to go on.", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
      }
      if waiting > 0 { Text("\(waiting) more after this").font(.callout).foregroundStyle(.secondary) }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
    .disabled(isAnswering)
  }

  /// An approval needs the very process that asked. A question can also be answered by a message.
  private var isOutOfReach: Bool { if case .approval = request.kind { request.reach != .live } else { request.reach == .none } }

  private func answer(_ command: Command) {
    isAnswering = true
    Task {
      // The card goes away when the server confirms. A failure leaves it here to try again.
      if await model.perform(command, on: model.server(thread.server)) { QuestionDraft.drop(request) } else { isAnswering = false }
    }
  }

  // MARK: Approval

  @ViewBuilder private func form(_ approval: PendingRequest.Approval) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Label(title(approval), systemImage: "exclamationmark.shield.fill").font(.headline).symbolRenderingMode(.multicolor)
      if let app = approval.appName { Text(app).foregroundStyle(.secondary).lineLimit(1) }
      Spacer(minLength: 8)
      if let override = approval.override {
        Button("Why am I asked this?") { explains = true }.buttonStyle(.link).font(.callout)
          .popover(isPresented: $explains) { Text(Self.explanation(override)).padding(14).frame(width: 300).fixedSize(horizontal: false, vertical: true) }
      }
    }
    if let reason = approval.reason, !reason.isEmpty { Text(reason).foregroundStyle(.secondary).textSelection(.enabled) }
    ScrollView {
      Group {
        if approval.hooks.isEmpty {
          Text(approval.prompt).font(.body.monospaced())
        } else {
          Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
            ForEach(approval.hooks.indices, id: \.self) { index in
              let hook = approval.hooks[index]
              GridRow {
                Text(hook.label).foregroundStyle(.secondary)
                Text([hook.name, hook.code].compactMap(\.self).joined(separator: "  ")).font(.body.monospaced())
              }
            }
          }
        }
      }
      .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    if let folder = approval.folder { Label(folder, systemImage: "folder").font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
    HStack {
      let rare = approval.decisions.filter { !["accept", "decline"].contains($0.id) }
      if !rare.isEmpty {
        Menu {
          ForEach(rare) { decision in
            Button { decide(decision) } label: {
              if let warning = decision.warning {
                Label(decision.label, systemImage: "exclamationmark.triangle")
                Text(warning)
              } else {
                Text(decision.label)
              }
            }
          }
        } label: {
          Image(systemName: "ellipsis")
        }
        .menuIndicator(.hidden).fixedSize().accessibilityLabel("More Choices").help("More choices")
      }
      Spacer()
      // Approving takes a click: Return would be too easy to hit.
      if let no = approval.decisions.first(where: { $0.id == "decline" }) { button(no) }
      if let yes = approval.decisions.first(where: { $0.id == "accept" }) { button(yes).buttonStyle(.glassProminent) }
    }
    .controlSize(.large).disabled(isOutOfReach)
  }

  private func button(_ decision: PendingRequest.Decision) -> some View {
    Button { decide(decision) } label: {
      if decision.warning == nil { Text(decision.label) } else { Label(decision.label, systemImage: "exclamationmark.triangle") }
    }
    .help(decision.warning ?? "")
  }

  private func title(_ approval: PendingRequest.Approval) -> String {
    if !approval.hooks.isEmpty { return "Run this repository’s push hooks?" }
    switch approval.kind {
    case "command": return "Run this command?"
    case "file-change", "file_change": return "Allow this file change?"
    case "file-read", "file_read": return "Allow reading this file?"
    case "mcp-elicitation", "mcp_elicitation": return "Allow access to this app?"
    case let kind where kind.contains("command"): return "Run this command?"
    case let kind where kind.contains("file"): return "Allow this file change?"
    default: return "Allow this?"
    }
  }

  /// T3's words.
  private static func explanation(_ override: String) -> String {
    override == "ask_rule"
      ? "Full access skips approvals, but an ask rule in the agent’s own settings matches this action, so it still asks. Remove or narrow that rule to stop these prompts."
      : "Full access skips approvals, but the agent still stops for a few safety checks of its own that no setting can skip, such as a delete whose path it can’t verify. Check the request and approve it if it’s what you expect."
  }

  private func decide(_ decision: PendingRequest.Decision) {
    answer(.decide(threadId: thread.id, requestId: request.id, decision: decision.id))
  }
}

/// What was picked and written so far. It outlives the card, so going to look something up in another thread loses nothing.
@Observable final class QuestionDraft {
  var picked: [String: Set<String>] = [:]
  var written: [String: String] = [:]
  var index = 0
  var isCollapsed = false

  private static var kept: [String: QuestionDraft] = [:]

  static func of(_ request: PendingRequest) -> QuestionDraft {
    if let draft = kept[request.id] { return draft }
    let draft = QuestionDraft()
    if case .questions(let questions) = request.kind {
      for question in questions where question.allowsOther && !question.beginning.isEmpty { draft.written[question.id] = question.beginning }
    }
    kept[request.id] = draft
    return draft
  }

  static func drop(_ request: PendingRequest) { kept[request.id] = nil }

  /// Written text wins over a picked option, or joins the picked ones when several are allowed. Nil while there is none.
  func answer(to question: PendingRequest.Question) -> JSON? {
    let other = (written[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let chosen = question.options.filter { picked[question.id]?.contains($0.id) == true }.map(\.value)
    if question.allowsSeveral {
      let all = chosen + (other.isEmpty ? [] : [other])
      return all.isEmpty || all.count < question.fewest || all.count > question.most ? nil : .array(all.map(JSON.string))
    }
    return (other.isEmpty ? chosen.first : other).map(JSON.string)
  }

  func isReady(_ question: PendingRequest.Question) -> Bool { answer(to: question) != nil || (question.isOptional && isUntouched(question)) }

  private func isUntouched(_ question: PendingRequest.Question) -> Bool {
    picked[question.id]?.isEmpty != false && (written[question.id] ?? "").allSatisfy(\.isWhitespace)
  }

  func isFull(_ question: PendingRequest.Question) -> Bool {
    question.allowsSeveral && (picked[question.id]?.count ?? 0) + ((written[question.id] ?? "").allSatisfy(\.isWhitespace) ? 0 : 1) >= question.most
  }

  func toggle(_ option: PendingRequest.Question.Option, in question: PendingRequest.Question) {
    var set = picked[question.id] ?? []
    if question.allowsSeveral {
      if isFull(question), !set.contains(option.id) { return }
      set.formSymmetricDifference([option.id])
    } else {
      set = [option.id]
      written[question.id] = nil
    }
    picked[question.id] = set
  }

  /// Every answer, or nil while one is missing. One that was passed over is left out.
  func answers(_ questions: [PendingRequest.Question]) -> [String: JSON]? {
    guard questions.allSatisfy(isReady) else { return nil }
    return Dictionary(uniqueKeysWithValues: questions.compactMap { question in answer(to: question).map { (question.id, $0) } })
  }
}

/// An agent's questions, one at a time.
struct QuestionForm: View {
  let questions: [PendingRequest.Question]
  let draft: QuestionDraft
  let canDismiss: Bool
  let takesKeys: Bool
  let send: ([String: JSON]) -> Void
  let dismiss: () -> Void
  @State private var goesBack = false
  @State private var goingOn: Task<Void, Never>?
  @State private var keys = UUID()
  @Environment(\.accessibilityReduceMotion) private var isStill

  private var question: PendingRequest.Question { questions[min(draft.index, questions.count - 1)] }
  private var isLast: Bool { draft.index >= questions.count - 1 }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      header
      if !draft.isCollapsed {
        VStack(alignment: .leading, spacing: 10) {
          Text(Self.words(question.text)).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          if let limits = limits(question) { Text(limits).font(.callout).foregroundStyle(.secondary) }
          options
          if question.allowsOther {
            TextField(
              question.options.isEmpty ? "Your answer" : "Something else",
              text: Binding(get: { draft.written[question.id] ?? "" }, set: { draft.written[question.id] = $0; goingOn?.cancel() }), axis: .vertical
            )
            .lineLimit(1...6).textFieldStyle(.roundedBorder).controlSize(.large).onSubmit(goOn)
          }
        }
        .id(question.id)
        .transition(isStill ? .opacity : .push(from: goesBack ? .leading : .trailing))
        HStack {
          if draft.index > 0 { Button("Back") { move(-1) } }
          Spacer()
          Button(isLast ? "Answer" : "Next", action: goOn)
            .buttonStyle(.glassProminent)
            .disabled(isLast ? draft.answers(questions) == nil : !draft.isReady(question))
        }
        .controlSize(.large)
      }
    }
    .clipped()
    .animation(.snappy(duration: 0.25), value: draft.index).animation(.snappy(duration: 0.25), value: draft.isCollapsed)
    .onAppear { if takesKeys { QuestionKeys.set(keys) { choose($0) } } }
    .onDisappear { QuestionKeys.drop(keys) }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Image(systemName: "questionmark.bubble").foregroundStyle(.tint)
      Text(draft.isCollapsed ? question.text : question.header).lineLimit(1)
      Spacer(minLength: 8)
      if questions.count > 1 { Text("\(draft.index + 1) of \(questions.count)").monospacedDigit() }
      Button(draft.isCollapsed ? "Show the Question" : "Hide the Question", systemImage: "chevron.down") { draft.isCollapsed.toggle() }
        .rotationEffect(.degrees(draft.isCollapsed ? 180 : 0)).help(draft.isCollapsed ? "Show the question and its options" : "Hide the question and its options")
      if canDismiss { Button("Dismiss", systemImage: "xmark", action: dismiss).help("Dismiss without answering") }
    }
    .font(.callout).foregroundStyle(.secondary).labelStyle(.iconOnly).buttonStyle(.borderless)
  }

  private var options: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(Array(question.options.enumerated()), id: \.element.id) { index, option in
        let isOn = draft.picked[question.id]?.contains(option.id) == true
        Button { pick(option) } label: { OptionRow(option: option, isOn: isOn, isMany: question.allowsSeveral, number: takesKeys && index < 9 ? index + 1 : nil) }
          .buttonStyle(.plain).disabled(draft.isFull(question) && !isOn)
          .accessibilityAddTraits(isOn ? .isSelected : [])
        if isOn, let preview = option.preview {
          ScrollView { Text(Self.words(preview)).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
            .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8)).padding(.leading, 30).padding(.bottom, 4)
        }
      }
    }
    .padding(.horizontal, -8)
  }

  /// Bold words, code and links, with the line breaks as they were written. Code between fences stands without them.
  static func words(_ text: String) -> AttributedString {
    let plain = text.replacing(/(?m)^```[^\n]*\n?/, with: "")
    return (try? AttributedString(markdown: plain, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(plain)
  }

  private func limits(_ question: PendingRequest.Question) -> String? {
    guard question.allowsSeveral else { return nil }
    return switch (question.fewest, question.most) {
    case (1, .max): "Pick one or more"
    case (let fewest, .max): "Pick at least \(fewest)"
    case (1, let most): "Pick up to \(most)"
    case (let fewest, let most): fewest == most ? "Pick \(most)" : "Pick \(fewest) to \(most)"
    }
  }

  /// A key for an option. False when there is none for it.
  private func choose(_ number: Int) -> Bool {
    guard !draft.isCollapsed, let option = question.options[safe: number - 1] else { return false }
    pick(option)
    return true
  }

  /// One choice is the whole answer, so it goes on by itself, late enough to see what was chosen. The last
  /// one waits for the button: what goes to the agent should never be a slip.
  private func pick(_ option: PendingRequest.Question.Option) {
    goingOn?.cancel()
    draft.toggle(option, in: question)
    guard !question.allowsSeveral, !isLast, option.preview == nil else { return }
    goingOn = Task {
      try? await Task.sleep(for: .milliseconds(220))
      if !Task.isCancelled { goOn() }
    }
  }

  private func goOn() {
    goingOn?.cancel()
    if !isLast { if draft.isReady(question) { move(1) } } else if let answers = draft.answers(questions) { send(answers) }
  }

  private func move(_ by: Int) {
    goingOn?.cancel()
    goesBack = by < 0
    draft.index = min(max(0, draft.index + by), questions.count - 1)
  }
}

private struct OptionRow: View {
  let option: PendingRequest.Question.Option
  let isOn: Bool
  let isMany: Bool
  let number: Int?
  @State private var isPointed = false

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: isOn ? (isMany ? "checkmark.square.fill" : "largecircle.fill.circle") : isMany ? "square" : "circle")
        .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
      VStack(alignment: .leading, spacing: 1) {
        Text(option.label)
        if !option.detail.isEmpty, option.detail != option.label { Text(option.detail).font(.callout).foregroundStyle(.secondary) }
      }
      .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      if let number { Text("⌥\(number)").font(.caption).monospacedDigit().foregroundStyle(.tertiary).accessibilityHidden(true) }
    }
    .padding(.horizontal, 8).padding(.vertical, 5)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.quaternary.opacity(isPointed ? 0.5 : 0), in: .rect(cornerRadius: 8))
    .contentShape(.rect).onHover { isPointed = $0 }
  }
}

/// The keys 1 to 9 for the question in front: with Option while writing, and alone elsewhere.
enum QuestionKeys {
  private static var taker: (id: UUID, take: (Int) -> Bool)?
  static func set(_ id: UUID, _ take: @escaping (Int) -> Bool) { taker = (id, take) }
  static func drop(_ id: UUID) { if taker?.id == id { taker = nil } }

  private static let digits = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

  static func handles(_ event: NSEvent, isWriting: Bool, isInMessageBox: Bool) -> Bool {
    guard let taker, let digit = digits[Int(event.keyCode)] else { return false }
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    guard (flags == .option && (isInMessageBox || !isWriting)) || (flags.isEmpty && !isWriting), !event.isARepeat else { return false }
    return taker.take(digit)
  }
}

/// What a subagent asks, answered from the thread that started it.
struct ChildRequest: View {
  @Environment(AppModel.self) private var model
  let asker: ThreadSummary
  @State private var thread: ThreadModel

  init(asker: ThreadSummary) {
    self.asker = asker
    _thread = State(initialValue: ThreadModel(id: asker.ref))
  }

  var body: some View {
    let connection = model.server(asker.serverId)?.connection
    Group {
      if let request = thread.pending.first {
        RequestCard(thread: asker.ref, request: request, waiting: thread.pending.count - 1, asker: asker, takesKeys: true).id(request.id)
      } else {
        HStack {
          Label(asker.needsAction ? "A subagent waits for you" : "A subagent needs your answer", systemImage: "person.2.wave.2")
          Spacer()
          Button("Open") { model.show(.thread(asker.id, title: asker.title)) }.buttonStyle(.glassProminent)
        }
        .padding(.horizontal, 16).padding(.vertical, 10).glassEffect(.regular, in: .rect(cornerRadius: 20))
      }
    }
    .task(id: connection.map(ObjectIdentifier.init)) { if let connection { thread.attach(connection) } }
    .onDisappear { thread.detach() }
  }
}
