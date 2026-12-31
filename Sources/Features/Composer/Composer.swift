import O2Core
import SwiftUI
import T3Kit

/// The message box below a thread and on the New Thread page.
package enum ComposerFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.composer = { AnyView(ComposerView(isRunning: $0)) }
    app.studioSteps["type"] = { value, window, _ in
      window.contentView?.first(PromptTextView.self)?.insertText(value, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    app.studioSteps["return"] = { _, window, _ in
      window.contentView?.first(PromptTextView.self)?.doCommand(by: #selector(NSResponder.insertNewline))
    }
  }
}

struct ComposerView: View {
  @Environment(AppModel.self) private var model
  let isRunning: Bool

  var body: some View {
    @Bindable var model = model
    VStack(alignment: .leading, spacing: 8) {
      PromptField(text: $model.draft, prompt: prompt) { Task { await model.send() } }
        .padding(.horizontal, 14).padding(.top, 12)
      HStack(spacing: 2) {
        Button("Attach a File", systemImage: "paperclip") {}.labelStyle(.iconOnly).disabled(true).help("Attachments aren’t in o2code yet")
        modeMenu
        Toggle("Plan", systemImage: "list.clipboard", isOn: $model.isPlanning).help("Plan first, without changing files")
        if case .newThread = model.destination {
          Toggle("Worktree", systemImage: "folder.badge.gearshape", isOn: $model.inNewWorktree).help("Work in a separate copy of the project")
        }
        Spacer()
        ModelMenu()
        sendButton
      }
      .toggleStyle(ComposerToggleStyle()).buttonStyle(ComposerButtonStyle()).menuStyle(.button).menuIndicator(.hidden)
      .padding(.horizontal, 8).padding(.bottom, 8)
    }
    .glassEffect(.regular, in: .rect(cornerRadius: 20))
  }

  private var prompt: String {
    if case .newThread = model.destination { return "Describe a task" }
    return isRunning ? "Add to what it’s doing" : "Ask for follow-up changes"
  }

  private var modeMenu: some View {
    Menu {
      Picker("Permissions", selection: Binding(get: { model.mode }, set: { model.mode = $0 })) {
        ForEach(RuntimeMode.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
      }
      .pickerStyle(.inline)
    } label: {
      Label(model.mode.title, systemImage: model.mode.symbol).labelStyle(.titleAndIcon)
    }
    .fixedSize().help("What the agent may do without asking")
  }

  @ViewBuilder private var sendButton: some View {
    let stops = isRunning && !model.canSend
    Button {
      if stops { model.stop() } else { Task { await model.send() } }
    } label: {
      Image(systemName: stops ? "stop.fill" : "arrow.up").font(.system(size: 13, weight: .bold)).frame(width: 18, height: 18)
    }
    .buttonStyle(.glassProminent).buttonBorderShape(.circle)
    .disabled(!stops && !model.canSend)
    .help(stops ? "Stop" : "Send")
    .accessibilityLabel(stops ? "Stop" : "Send")
    .contextMenu {
      if isRunning, model.canSend { Button("Send When Done") { Task { await model.send(.queue) } } }
    }
    .padding(.leading, 6)
  }
}

/// Quiet text buttons that light up under the pointer.
private struct ComposerButtonStyle: ButtonStyle {
  var isOn = false
  @State private var isHovered = false
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
      .padding(.horizontal, 8).frame(height: 28)
      .background(.primary.opacity(configuration.isPressed ? 0.14 : isHovered && isEnabled ? 0.08 : 0), in: .capsule)
      .opacity(isEnabled ? 1 : 0.4)
      .contentShape(.capsule).onHover { isHovered = $0 }
  }
}

private struct ComposerToggleStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Button { configuration.isOn.toggle() } label: { configuration.label }
      .buttonStyle(ComposerButtonStyle(isOn: configuration.isOn))
      .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
  }
}

extension RuntimeMode {
  var title: String {
    switch self {
    case .askFirst: "Ask First"
    case .acceptEdits: "Accept Edits"
    case .auto: "Auto"
    case .fullAccess: "Full Access"
    }
  }

  var symbol: String {
    switch self {
    case .askFirst: "hand.raised"
    case .acceptEdits: "pencil"
    case .auto: "wand.and.sparkles"
    case .fullAccess: "lock.open"
    }
  }
}

private struct ModelMenu: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    let choice = model.choice
    let current = model.server?.agent(choice?.agentId)?.models.first { $0.id == choice?.model }
    Menu {
      ForEach((model.server?.agents ?? []).filter { $0.isReady && !$0.models.isEmpty }) { agent in
        Section(agent.name) {
          Picker(agent.name, selection: Binding(get: { choice.map { [$0.agentId, $0.model] } }, set: select)) {
            ForEach(agent.models) { Text($0.name).tag(Optional([agent.id, $0.id])) }
          }
          .pickerStyle(.inline).labelsHidden()
        }
      }
    } label: {
      Text(current?.name ?? choice?.model ?? "Model")
    }
    .fixedSize().help("Model")
    if let choice, let options = current?.options.filter({ !$0.choices.isEmpty }), !options.isEmpty {
      Menu {
        ForEach(options) { option in
          Picker(option.label, selection: Binding(get: { value(option, choice) }, set: { set(option, $0, choice) })) {
            ForEach(option.choices) { Text($0.label).tag($0.id) }
          }
          .pickerStyle(.inline)
        }
      } label: {
        let shown = options.first(where: \.isReasoning) ?? options[0]
        Text(shown.choices.first { $0.id == value(shown, choice) }?.label ?? shown.label).foregroundStyle(.secondary)
      }
      .fixedSize().help("Model options")
    }
  }

  private func select(_ pair: [String]?) {
    guard let pair, [model.choice?.agentId, model.choice?.model] != pair else { return }
    model.choice = ModelChoice(agentId: pair[0], model: pair[1])
  }

  private func value(_ option: Agent.Option, _ choice: ModelChoice) -> String {
    choice.options[option.id]?.string ?? option.choices.first(where: \.isDefault)?.id ?? ""
  }

  private func set(_ option: Agent.Option, _ value: String, _ choice: ModelChoice) {
    var next = choice
    next.options[option.id] = .string(value)
    model.choice = next
  }
}
