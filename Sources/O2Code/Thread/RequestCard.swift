import O2Core
import SwiftUI
import T3Kit

/// What the agent waits for, answered above the composer.
struct RequestCard: View {
  @Environment(AppModel.self) private var model
  let threadId: String
  let request: PendingRequest
  let waiting: Int
  @State private var picked: [String: Set<String>] = [:]
  @State private var written: [String: String] = [:]
  @State private var isAnswering = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      switch request.kind {
      case .approval(let kind, let prompt, let folder, let reason, let decisions): approval(kind, prompt, folder, reason, decisions)
      case .questions(let questions): form(questions)
      }
      if waiting > 0 { Text("\(waiting) more after this").font(.callout).foregroundStyle(.secondary) }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
    .disabled(isAnswering)
  }

  @ViewBuilder private func approval(_ kind: String, _ prompt: String, _ folder: String?, _ reason: String?, _ decisions: [PendingRequest.Decision]) -> some View {
    Label(title(kind), systemImage: "exclamationmark.shield.fill").font(.headline).symbolRenderingMode(.multicolor)
    if let reason, !reason.isEmpty { Text(reason).foregroundStyle(.secondary) }
    ScrollView {
      Text(prompt).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(10)
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    if let folder { Label(folder, systemImage: "folder").font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
    HStack {
      // Saying no sits apart from saying yes. Approving takes a click: Return would be too easy to hit.
      ForEach(decisions.filter { !Self.allows($0) }) { decision in
        Button(decision.label, role: .destructive) { decide(decision) }
      }
      Spacer()
      let allowing = decisions.filter(Self.allows)
      ForEach(allowing.dropFirst().reversed()) { decision in Button(decision.label) { decide(decision) } }
      if let first = allowing.first { Button(first.label) { decide(first) }.buttonStyle(.glassProminent) }
    }
    .controlSize(.large)
  }

  private static func allows(_ decision: PendingRequest.Decision) -> Bool { decision.id.hasPrefix("accept") }

  private func title(_ kind: String) -> String {
    if kind.contains("command") { return "Run this command?" }
    if kind.contains("file") { return "Allow this file change?" }
    return "Allow this?"
  }

  private func decide(_ decision: PendingRequest.Decision) {
    answer(.decide(threadId: threadId, requestId: request.id, decision: decision.id))
  }

  private func answer(_ command: Command) {
    isAnswering = true
    Task {
      // The card goes away when the server confirms. A failure leaves it here to try again.
      if await !model.perform(command) { isAnswering = false }
    }
  }

  @ViewBuilder private func form(_ questions: [PendingRequest.Question]) -> some View {
    ForEach(questions) { question in
      VStack(alignment: .leading, spacing: 8) {
        Text(question.text).font(.headline)
        if let limits = limits(question) { Text(limits).font(.callout).foregroundStyle(.secondary) }
        ForEach(question.options) { option in
          Button { toggle(option, in: question) } label: { row(option, isOn: picked[question.id]?.contains(option.id) == true, question) }
            .buttonStyle(.plain).disabled(isFull(question) && picked[question.id]?.contains(option.id) != true)
        }
        if question.allowsOther {
          TextField(question.options.isEmpty ? "Your answer" : "Something else", text: Binding(get: { written[question.id] ?? "" }, set: { written[question.id] = $0 }))
            .textFieldStyle(.roundedBorder).controlSize(.large)
        }
      }
    }
    HStack {
      Spacer()
      Button("Answer") { answer(.answer(threadId: threadId, requestId: request.id, answers: answers(questions))) }
        .buttonStyle(.glassProminent).controlSize(.large)
        .disabled(!questions.allSatisfy(isAnswered))
    }
  }

  private func row(_ option: PendingRequest.Question.Option, isOn: Bool, _ question: PendingRequest.Question) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: isOn ? (question.allowsSeveral ? "checkmark.square.fill" : "largecircle.fill.circle") : question.allowsSeveral ? "square" : "circle")
        .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
      VStack(alignment: .leading, spacing: 1) {
        Text(option.label)
        if !option.detail.isEmpty { Text(option.detail).font(.callout).foregroundStyle(.secondary) }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
    .accessibilityAddTraits(isOn ? .isSelected : [])
  }

  private func toggle(_ option: PendingRequest.Question.Option, in question: PendingRequest.Question) {
    var set = picked[question.id] ?? []
    if question.allowsSeveral { set.formSymmetricDifference([option.id]) } else { set = [option.id] }
    picked[question.id] = set
    if !question.allowsSeveral { written[question.id] = nil }
  }

  private func count(_ question: PendingRequest.Question) -> Int {
    guard let answer = answers([question])[question.id] else { return 0 }
    return answer.array?.count ?? 1
  }

  private func isAnswered(_ question: PendingRequest.Question) -> Bool {
    question.allowsSeveral ? count(question) >= question.fewest && count(question) <= question.most : count(question) > 0
  }

  private func isFull(_ question: PendingRequest.Question) -> Bool { question.allowsSeveral && count(question) >= question.most }

  private func limits(_ question: PendingRequest.Question) -> String? {
    guard question.allowsSeveral else { return nil }
    return switch (question.fewest, question.most) {
    case (1, .max): "Pick one or more"
    case (let fewest, .max): "Pick at least \(fewest)"
    case (1, let most): "Pick up to \(most)"
    case (let fewest, let most): fewest == most ? "Pick \(most)" : "Pick \(fewest) to \(most)"
    }
  }

  /// Written text wins over a picked option, or joins the picked ones when several are allowed.
  private func answers(_ questions: [PendingRequest.Question]) -> [String: JSON] {
    var answers: [String: JSON] = [:]
    for question in questions {
      let other = (written[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let chosen = question.options.filter { picked[question.id]?.contains($0.id) == true }.map(\.value)
      if question.allowsSeveral {
        let all = chosen + (other.isEmpty ? [] : [other])
        if !all.isEmpty { answers[question.id] = .array(all.map(JSON.string)) }
      } else if let one = other.isEmpty ? chosen.first : other {
        answers[question.id] = .string(one)
      }
    }
    return answers
  }
}
