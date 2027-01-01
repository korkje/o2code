import O2Core
import SwiftUI
import T3Kit

/// What a running turn is at, for the two rows that show it. They follow it on their own, so the
/// text around them is left alone while an agent goes from step to step.
@Observable final class LiveActivity {
  var since: Date?
  fileprivate(set) var symbol = "brain"
  fileprivate(set) var label = "Thinking"
  /// The last thing it thought, above the step that came of it.
  fileprivate(set) var thought: String?
  fileprivate(set) var size = 13.0
  fileprivate(set) var opens: (() -> Void)?

  func show(_ entries: [Entry], isOpen: Bool, folder: String?, size: Double, open: @escaping () -> Void) {
    let steps = entries.filter { $0.work != nil }
    // Looking something up is over in no time, so one that seems to run beside another step waits for it.
    let running = steps.filter(\.isRunning)
    let step = running.last { [.read, .fileSearch, .codeSearch].contains($0.work?.action) == false } ?? running.last ?? steps.last
    let thinks = steps.last { $0.work?.action == .thought }
    let thought = isOpen ? nil : thinks.map { Thought.now($0.content.text) }.flatMap { $0.isEmpty ? nil : $0 }
    let isThought = step?.work?.action == .thought
    set(\.symbol, step?.work.map { BlockRenderer.symbol($0.symbol) } ?? "brain")
    set(\.label, isThought ? "Thinking" : step?.work.map { Work.short($0.live, in: folder) } ?? "Thinking")
    set(\.thought, thought)
    set(\.size, size - 1)
    opens = steps.isEmpty ? nil : open
  }

  private func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<LiveActivity, Value>, _ value: Value) {
    if self[keyPath: path] != value { self[keyPath: path] = value }
  }
}

/// "Working for 2m 14s" above all that a running turn does.
struct WorkingRow: View {
  let activity: LiveActivity
  let item: InlineItem

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      TimelineView(.periodic(from: activity.since ?? .now, by: 1)) { context in
        Text(activity.since.map { "Working for \(Transcript.format(duration: context.date.timeIntervalSince($0)))" } ?? "Working…")
          .font(.system(size: activity.size)).monospacedDigit().foregroundStyle(.secondary)
      }
      Divider()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

/// The step an agent is at.
struct ActivityRow: View {
  let activity: LiveActivity
  let item: InlineItem

  var body: some View {
    Button { activity.opens?() } label: {
      VStack(alignment: .leading, spacing: 7) {
        if let thought = activity.thought {
          row("brain") { Text(thought).lineLimit(4).fixedSize(horizontal: false, vertical: true) }
        }
        row(activity.symbol) { ShiningText(text: activity.label, size: activity.size) }
      }
      .font(.system(size: activity.size)).foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
      .onGeometryChange(for: Double.self) { $0.size.height } action: { item.height = ceil($0) + 8 }
    }
    .buttonStyle(.plain).disabled(activity.opens == nil)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .accessibilityHint("Shows what it did since its last message")
  }

  private func row(_ symbol: String, @ViewBuilder text: () -> some View) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Image(systemName: symbol).frame(width: 24, alignment: .leading)
      text()
    }
  }
}

/// Text that a soft light passes over. The window server moves the light, so it costs the app nothing.
private struct ShiningText: NSViewRepresentable {
  let text: String
  let size: Double
  @Environment(\.accessibilityReduceMotion) private var isStill

  final class Label: NSTextField {
    private let light = CAGradientLayer()
    var shines = false { didSet { if shines != oldValue { needsLayout = true } } }

    override func layout() {
      super.layout()
      guard let layer else { return }
      guard shines else { layer.mask = nil; return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      light.frame = layer.bounds
      light.startPoint = CGPoint(x: 0, y: 0.5)
      light.endPoint = CGPoint(x: 1, y: 0.5)
      light.colors = [0.55, 1, 0.55].map { CGColor(gray: 0, alpha: $0) }
      light.locations = [-0.6, -0.3, 0]
      layer.mask = light
      CATransaction.commit()
      if light.animation(forKey: "shine") == nil { shine() }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // A layer forgets its animations when it leaves the window.
      if window != nil { light.removeAnimation(forKey: "shine"); needsLayout = true }
    }

    private func shine() {
      let move = CABasicAnimation(keyPath: "locations")
      move.fromValue = [-0.6, -0.3, 0]
      move.toValue = [1, 1.3, 1.6]
      move.duration = 1.8
      move.repeatCount = .infinity
      light.add(move, forKey: "shine")
    }
  }

  func makeNSView(context: Context) -> Label {
    let label = Label(labelWithString: text)
    label.wantsLayer = true
    label.lineBreakMode = .byTruncatingTail
    label.textColor = .labelColor
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
  }

  func updateNSView(_ label: Label, context: Context) {
    if label.stringValue != text { label.stringValue = text }
    label.font = .systemFont(ofSize: size)
    label.shines = !isStill
  }
}
