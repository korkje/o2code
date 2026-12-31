import O2Core
import SwiftUI
import T3Kit

/// A model and how hard it thinks. Null stands for what the label `none` says, where there is such a choice.
struct ModelSetting: View {
  let path: String
  let title: String
  var note = ""
  var none: String?
  let targets: [Target]

  var body: some View {
    Setting(path: path, title: title, note: note, targets: targets) { value, set in
      ModelPickers(title: title, value: value, none: none, agents: targets.first?.server.agents ?? [], set: set)
    }
  }
}

private struct ModelPickers: View {
  let title: String
  /// Nil when machines differ.
  let value: JSON?
  let none: String?
  let agents: [Agent]
  let set: (JSON) -> Void

  var body: some View {
    let agent = value?["instanceId"]?.string
    let model = value?["model"]?.string
    let chosen = agents.first { $0.id == agent }?.models.first { $0.id == model }
    let selection: String? = value.map { _ in agent.flatMap { agent in model.map { "\(agent)\n\($0)" } } ?? "" }
    HStack {
      Picker(title, selection: Binding<String?>(get: { selection }, set: choose)) {
        if value == nil { Text("Mixed").tag(String?.none) }
        if let none { Text(none).tag(String?.some("")) }
        if chosen == nil, let selection, !selection.isEmpty { Text("\(model ?? "Model") (unavailable)").tag(String?.some(selection)) }
        ForEach(agents.filter { $0.isReady && !$0.models.isEmpty }) { agent in
          Section(agent.name) {
            ForEach(agent.models) { Text($0.name).tag(String?.some("\(agent.id)\n\($0.id)")) }
          }
        }
      }
      .labelsHidden().fixedSize()
      ForEach(chosen?.options ?? []) { option in
        if !option.choices.isEmpty { picker(option) }
      }
    }
  }

  private func choose(_ selection: String?) {
    guard let selection else { return }
    let parts = selection.split(separator: "\n", maxSplits: 1).map(String.init)
    set(parts.count == 2 ? ["instanceId": .string(parts[0]), "model": .string(parts[1])] : .null)
  }

  private func picker(_ option: Agent.Option) -> some View {
    let chosen = value?["options"]?.array?.first { $0["id"]?.string == option.id }?["value"]?.string
    let fallback = (option.choices.first(where: \.isDefault) ?? option.choices.first)?.id ?? ""
    return Picker(option.label, selection: Binding(
      get: { chosen ?? fallback },
      set: { new in
        guard let value else { return }
        let others = (value["options"]?.array ?? []).filter { $0["id"]?.string != option.id }
        set(value.setting("options", .array(others + [["id": .string(option.id), "value": .string(new)]])))
      })
    ) {
      ForEach(option.choices) { Text($0.label).tag($0.id) }
    }
    .labelsHidden().fixedSize().help(option.label).accessibilityLabel(option.label)
  }
}
