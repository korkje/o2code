import O2Core
import SwiftUI

/// The question of which agents T3 may read. Each machine keeps its own answer per agent.
struct AccessQuestion: View {
  @Environment(AppModel.self) private var model
  let prompts: [AccessPrompt]
  var done: () -> Void = {}
  /// Set where the question can be put off, which a sheet allows and the page does not.
  var later: (() -> Void)?
  private let store = UsageStore.shared
  @State private var declined: Set<String> = []
  @State private var saving = false
  @State private var failure: String?

  var body: some View {
    let machines = prompts.reduce(into: [(id: String, name: String)]()) { list, prompt in
      if !list.contains(where: { $0.id == prompt.serverId }) { list.append((prompt.serverId, prompt.serverName)) }
    }
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Show agent usage?").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Text("T3 Code reads these from each agent, system-wide. Pick which agents to allow.").foregroundStyle(.secondary)
      }
      ForEach(machines, id: \.id) { machine in
        VStack(alignment: .leading, spacing: 10) {
          if machines.count > 1 { Text(machine.name).font(.headline) }
          ForEach(prompts.filter { $0.serverId == machine.id }) { prompt in row(prompt) }
        }
      }
      if let failure {
        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
      }
      HStack {
        if let later { Button("Not Now", action: later).keyboardShortcut(.cancelAction) }
        Spacer()
        Button("Don’t Allow") { answer([]) }
        Button("Allow") { answer(Set(prompts.map(\.id)).subtracting(declined)) }
          .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(prompts.allSatisfy { declined.contains($0.id) })
      }
      .disabled(saving)
    }
    .frame(maxWidth: 420, alignment: .leading)
    .frame(maxWidth: .infinity)
  }

  private func row(_ prompt: AccessPrompt) -> some View {
    let provider = store.facts[prompt.serverId]?.providers.first { $0.instanceId == prompt.instanceId }
    let name = Access.name(provider, driver: prompt.driver, instanceId: prompt.instanceId)
    return HStack(spacing: 10) {
      AgentMark(driver: prompt.driver, name: name).frame(width: 22, height: 22)
      VStack(alignment: .leading) {
        Text(name)
        Text(Access.reads(prompt.driver)).font(.callout).foregroundStyle(.secondary)
      }
      Spacer()
      Toggle(
        name,
        isOn: Binding(
          get: { !declined.contains(prompt.id) },
          set: { on in if on { declined.remove(prompt.id) } else { declined.insert(prompt.id) } })
      )
      .toggleStyle(.switch).controlSize(.mini).labelsHidden().disabled(saving)
      .accessibilityHint(Access.reads(prompt.driver))
    }
  }

  private func answer(_ allowed: Set<String>) {
    saving = true
    failure = nil
    Task {
      failure = await store.answer(prompts, allowed: allowed, model: model)
      saving = false
      if failure == nil { done() }
    }
  }
}

/// The same question from outside the page. Closing without an answer asks again next time.
struct AccessSheet: View {
  let prompts: [AccessPrompt]
  let close: () -> Void

  var body: some View {
    AccessQuestion(prompts: prompts, done: close, later: close)
      .padding(20)
      .frame(width: 440)
  }
}
