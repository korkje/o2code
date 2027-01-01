import O2Core
import SwiftUI
import T3Kit

/// A question a run waits on a person for.
struct QuestionCard: View {
  @Environment(AppModel.self) private var model
  let server: Server
  let question: WorkflowQuestion
  /// The run that asks, on the page, where number keys pick a choice and an answer is remembered.
  var node: RunNode?
  var feed: Feed?
  /// Nil until a reason is asked for.
  @State private var reason: String?
  /// The choice that was pressed without the reason it needs.
  @State private var needsReason: String?
  @State private var isBusy = false
  @FocusState private var isTypingReason: Bool

  private var armed: String? {
    node == nil || PageState.shared.armed?.question != question.id ? nil : PageState.shared.armed?.choice
  }

  var body: some View {
    let view = QuestionView(question)
    GroupBox {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 6) {
          Label("Needs you", systemImage: "questionmark.circle.fill").foregroundStyle(.orange).fontWeight(.medium)
          Text("asked \(Wording.ago(question.askedAt)) · the run waits for you").foregroundStyle(.secondary)
        }
        .font(.callout)
        Text(view.title).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        if let body = view.body { RunText(text: body) }
        if !view.links.isEmpty {
          Flow {
            ForEach(view.links, id: \.url) { link in
              Button(link.label, systemImage: "arrow.up.forward.square") { QuestionView.webAddress(link.url).map { model.open(link: $0) } }
                .help(link.url)
            }
          }
        }
        Flow {
          ForEach(Array(view.choices.enumerated()), id: \.offset) { index, choice in
            VStack(alignment: .leading, spacing: 3) {
              choiceButton(choice, isFirst: armed.map { $0 == choice.value } ?? (index == 0))
                .help(node != nil && index < 9 ? "Press \(index + 1), then Return" : "")
              if let description = choice.description {
                Text(description).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                  .frame(maxWidth: 220, alignment: .leading)
              }
            }
          }
        }
        if let choice = view.choices.first(where: { $0.value == armed }) {
          Text(
            choice.requireReason && given.isEmpty
              ? "\(choice.value) needs a reason. Press R, write it, then press Return."
              : "Answer \(choice.value)? Press Return, or Escape to leave it."
          )
          .font(.callout).foregroundStyle(.secondary)
        }
        if view.choices.isEmpty { Text("This question cannot be answered here.").foregroundStyle(.secondary) }
        HStack(spacing: 14) {
          if reason == nil, !view.choices.isEmpty {
            Button("Add a Reason") {
              reason = ""
              isTypingReason = true
            }
          }
          if let thread = question.threadId {
            Button("Ask the Agent First") { Threads.open(thread, environment: question.environmentId, from: server, model: model) }
          }
        }
        .buttonStyle(.link).font(.callout)
        if reason != nil {
          TextField(
            "Reason", text: Binding(get: { reason ?? "" }, set: { reason = $0 }),
            prompt: Text("Why, in a sentence. It goes with whichever answer you pick."), axis: .vertical
          )
          .textFieldStyle(.roundedBorder).labelsHidden().lineLimit(1...4).focused($isTypingReason)
          .accessibilityLabel("Reason for \(view.title)")
          .onSubmit { view.choices.first { $0.value == armed }.map(choose) }
          if let needsReason, given.isEmpty { Text("\(needsReason) needs a reason.").font(.caption).foregroundStyle(.secondary) }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(6)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Question: \(view.title)")
    .onChange(of: PageState.shared.sends) { view.choices.first { $0.value == armed }.map(choose) }
    .onChange(of: PageState.shared.reasonAsks) {
      guard node != nil else { return }
      reason = reason ?? ""
      isTypingReason = true
    }
  }

  private var given: String { reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

  @ViewBuilder private func choiceButton(_ choice: QuestionView.Choice, isFirst: Bool) -> some View {
    let button = Button(choice.value) { choose(choice) }.disabled(isBusy || server.status != .online)
    if isFirst { button.buttonStyle(.borderedProminent) } else { button }
  }

  private func choose(_ choice: QuestionView.Choice) {
    // The server refuses it without a reason, so the field opens and says so instead.
    if choice.requireReason, given.isEmpty {
      needsReason = choice.value
      reason = reason ?? ""
      isTypingReason = true
      return
    }
    isBusy = true
    Task {
      if await Automations.shared.answer(question, choice: choice.value, reason: given, on: server, model: model), let node, let feed {
        PageState.shared.record(choice.value, node, feed: feed, server: server.id)
      }
      isBusy = false
    }
  }
}

/// Lays views out in a row and wraps them, since a question can offer many choices.
struct Flow: Layout {
  var spacing = 8.0

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(subviews, width: proposal.width ?? .infinity).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (view, place) in zip(subviews, arrange(subviews, width: bounds.width).places) {
      view.place(at: CGPoint(x: bounds.minX + place.x, y: bounds.minY + place.y), proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
  }

  private func arrange(_ subviews: Subviews, width: Double) -> (places: [CGPoint], size: CGSize) {
    var places: [CGPoint] = []
    var (x, y, row, widest) = (0.0, 0.0, 0.0, 0.0)
    for view in subviews {
      let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
      if x > 0, x + size.width > width {
        (x, y, row) = (0, y + row + spacing, 0)
      }
      places.append(CGPoint(x: x, y: y))
      x += size.width + spacing
      row = max(row, size.height)
      widest = max(widest, x - spacing)
    }
    return (places, CGSize(width: widest, height: y + row))
  }
}
