import AppKit
import O2Core
import SwiftUI
import T3Kit

/// Starting a run with arguments. T3 lets only its agents and its command line start one, so this
/// writes the command, or the message that asks an agent.
@Observable final class StartModel {
  let serverId: Server.ID
  var workflow: String
  var input = "{}"
  /// Names the run: the same key starts it once.
  var key: String

  init(server: Server, workflow: String, now: Date = .now) {
    serverId = server.id
    self.workflow = workflow
    key = "o2-\(Int(now.timeIntervalSince1970))"
  }

  /// The arguments on one line, or nil while they are not a JSON object.
  var arguments: String? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return "{}" }
    guard let value = try? JSON.parse(text), value.object != nil else { return nil }
    return value.serialized()
  }

  /// For a shell on the server's machine.
  var command: String? {
    arguments.map { "t3 workflow start \(Self.quoted(workflow)) --input \(Self.quoted($0)) --key \(Self.quoted(key))" }
  }

  var request: String? {
    arguments.map { "Start the `\(workflow)` workflow with this input, and tell me the run’s state:\n\n```json\n\($0)\n```" }
  }

  static func quoted(_ text: String) -> String {
    let plain = !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_./".contains($0)) }
    return plain ? text : "'\(text.replacingOccurrences(of: "'", with: #"'\''"#))'"
  }

  /// Puts the request in a new thread's message box, for the person to send.
  func askAgent(model: AppModel) {
    guard let request, let server = model.server(serverId) else { return }
    let open = model.projects.first { $0.serverId == server.id }
    model.destination = .newThread(open?.ref)
    model.draft = model.draft.isEmpty ? request : "\(model.draft)\n\n\(request)"
  }
}

struct StartSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @Bindable var start: StartModel
  @State private var copied = false

  var body: some View {
    let server = model.server(start.serverId)
    let workflows = Automations.shared.feed(start.serverId).snapshot.workflows
    VStack(spacing: 0) {
      Form {
        Section {
          Picker("Workflow", selection: $start.workflow) {
            ForEach(workflows) { Text($0.name).tag($0.name) }
          }
          VStack(alignment: .leading, spacing: 4) {
            Text("Arguments")
            TextEditor(text: $start.input)
              .font(.body.monospaced())
              .autocorrectionDisabled()
              .scrollContentBackground(.hidden)
              .frame(minHeight: 90)
              .accessibilityLabel("Arguments as JSON")
          }
          if start.arguments == nil {
            Label("Arguments must be a JSON object, such as {\"name\": \"staging\"}.", systemImage: "exclamationmark.triangle")
              .foregroundStyle(.red).font(.callout)
          }
        } header: {
          Text("Start a Workflow")
        } footer: {
          Text(
            "T3 Code lets only its agents and its command line start a run. Ask an Agent writes the message in a new thread for you to send. The command runs in a terminal on \(server?.name ?? "the server’s machine")."
          )
          .foregroundStyle(.secondary).font(.callout)
        }
        if let command = start.command {
          Section("Command") {
            Text(command).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .formStyle(.grouped)
      HStack {
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        Button(copied ? "Copied" : "Copy Command") {
          guard let command = start.command else { return }
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(command, forType: .string)
          copied = true
        }
        .disabled(start.command == nil)
        Button("Ask an Agent") {
          dismiss()
          start.askAgent(model: model)
        }
        .keyboardShortcut(.defaultAction)
        .disabled(start.request == nil || server?.status != .online || !model.projects.contains { $0.serverId == start.serverId })
      }
      .padding(16)
    }
    .frame(width: 520, height: 460)
    .onChange(of: start.command) { copied = false }
  }
}
