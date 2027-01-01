import O2Core
import SwiftUI
import T3Kit

/// The agent's latest list of tasks: the step it is at, and all of them when opened.
struct TaskRows: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  @State private var isOpen = false

  var body: some View {
    let steps = model.openThread?.id == thread.ref ? model.openThread?.detail.tasks ?? [] : []
    if !steps.isEmpty {
      let done = steps.count { $0.state == .completed }
      let current = steps.first { $0.state == .running } ?? steps.first { $0.state == .pending }
      VStack(alignment: .leading, spacing: 0) {
        Button { withAnimation(.snappy(duration: 0.2)) { isOpen.toggle() } } label: {
          HStack(spacing: 6) {
            Label(isOpen ? "Tasks" : current?.text ?? "All tasks done", systemImage: "checklist").lineLimit(1)
            Spacer(minLength: 4)
            Text("\(done)/\(steps.count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
            Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0))
          }
          .contentShape(.rect)
        }
        .help(isOpen ? "Show only the current task" : current?.text ?? "All tasks done")
        .accessibilityLabel("Tasks, \(done) of \(steps.count) done").accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        if isOpen {
          VStack(alignment: .leading, spacing: 5) {
            ForEach(steps.indices, id: \.self) { index in
              let step = steps[index]
              HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: step.state == .completed ? "checkmark.circle.fill" : step.state == .running ? "circle.dotted.circle" : "circle")
                  .imageScale(.small).foregroundStyle(step.state == .running ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                Text(step.text).foregroundStyle(step.state == .running ? .primary : .secondary).fixedSize(horizontal: false, vertical: true)
              }
              .accessibilityElement(children: .combine)
              .accessibilityValue(step.state == .completed ? "Done" : step.state == .running ? "Running" : "Not started")
            }
          }
          .font(.callout).padding(.leading, 34).padding(.trailing, 8).padding(.vertical, 4)
          .transition(.opacity)
        }
      }
    }
  }
}
