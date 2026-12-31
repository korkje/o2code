import O2Core
import SwiftUI
import T3Kit

/// One request a webhook received.
struct Delivery: Identifiable, Equatable {
  var id: String
  var receivedAt = ""
  var method = ""
  var outcome = ""
  var signatureVerified = false
  var pendingWindow = false
  var missingFields: [String] = []
  var error: String?

  init?(_ json: JSON) {
    guard let id = json["id"]?.string else { return nil }
    self.id = id
    receivedAt = json["receivedAt"]?.string ?? ""
    method = json["method"]?.string ?? ""
    outcome = json["outcome"]?.string ?? ""
    signatureVerified = json["signatureVerified"]?.bool ?? false
    pendingWindow = json["pendingWindow"]?.bool ?? false
    missingFields = (json["missingFields"]?.array ?? []).compactMap(\.string)
    error = json["error"]?.string
  }

  var label: String { ScheduleWords.delivery(outcome, pendingWindow: pendingWindow) }
}

/// The recent requests to a task's webhook, and one of them in full.
@Observable final class DeliveriesModel {
  let serverId: Server.ID
  let task: ScheduledTask
  private(set) var deliveries: [Delivery]?
  private(set) var failure: String?
  var selected: String? { didSet { if selected != oldValue { opened = nil } } }
  /// The picked request as the server keeps it.
  private(set) var opened: JSON?

  init(server: Server, task: ScheduledTask) {
    serverId = server.id
    self.task = task
  }

  func load(on server: Server) async {
    failure = nil
    do {
      let value = try await ask(server, "scheduledTasks.listWebhookDeliveries", ["id": .string(task.id), "acceptAnyOutcome": true])
      deliveries = (value["deliveries"]?.array ?? []).compactMap(Delivery.init)
    } catch is CancellationError {
    } catch {
      failure = error.localizedDescription
    }
  }

  func open(_ id: String, on server: Server) async {
    do {
      let value = try await ask(
        server, "scheduledTasks.getWebhookDelivery", ["id": .string(task.id), "deliveryId": .string(id), "acceptAnyOutcome": true])
      if selected == id { opened = value["delivery"] }
    } catch is CancellationError {
    } catch {
      failure = error.localizedDescription
    }
  }

  private func ask(_ server: Server, _ method: String, _ payload: JSON) async throws -> JSON {
    guard server.status == .online, let connection = server.connection else { throw Offline(name: server.name) }
    return try await connection.call(method, payload, limit: .seconds(30))
  }
}

struct DeliveriesSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @Bindable var deliveries: DeliveriesModel

  var body: some View {
    let server = model.server(deliveries.serverId)
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Deliveries · \(deliveries.task.title)").font(.headline)
        Text("Recent requests to this task’s webhook URL.").font(.callout).foregroundStyle(.secondary)
      }
      .padding(16)
      Divider()
      if let failure = deliveries.failure {
        Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red).padding(16)
      }
      Group {
        if let id = deliveries.selected, let summary = deliveries.deliveries?.first(where: { $0.id == id }) {
          DeliveryDetail(summary: summary, delivery: deliveries.opened)
            .task(id: id) { if let server { await deliveries.open(id, on: server) } }
        } else if let list = deliveries.deliveries {
          if list.isEmpty {
            ContentUnavailableView("No Requests Yet", systemImage: "tray")
          } else {
            List(list) { delivery in
              Button { deliveries.selected = delivery.id } label: { row(delivery) }.buttonStyle(.plain)
            }
            .listStyle(.inset)
          }
        } else if deliveries.failure == nil {
          ProgressView("Loading requests…")
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      HStack {
        if deliveries.selected != nil {
          Button("Back") { deliveries.selected = nil }
        } else {
          Button("Refresh") { Task { if let server { await deliveries.load(on: server) } } }
        }
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      .padding(16)
    }
    .frame(width: 560, height: 480)
    .task { if let server { await deliveries.load(on: server) } }
  }

  private func row(_ delivery: Delivery) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(delivery.label).fontWeight(.medium)
        .foregroundStyle(["dispatch_failed", "rejected_signature"].contains(delivery.outcome) ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
      Text(delivery.method).font(.callout).foregroundStyle(.secondary)
      if !delivery.missingFields.isEmpty {
        Text(delivery.missingFields.count == 1 ? "1 empty placeholder" : "\(delivery.missingFields.count) empty placeholders")
          .font(.callout).foregroundStyle(.orange)
      }
      Spacer()
      Text(Wording.ago(delivery.receivedAt)).font(.callout).foregroundStyle(.secondary)
    }
    .padding(.vertical, 3).contentShape(.rect)
    .accessibilityElement(children: .combine)
  }
}

private struct DeliveryDetail: View {
  let summary: Delivery
  let delivery: JSON?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .firstTextBaseline) {
          Text(summary.label).font(.headline)
          Text("\(summary.method) · \(ScheduleWords.dateTime(summary.receivedAt))").foregroundStyle(.secondary)
          if summary.signatureVerified { Label("Signature verified", systemImage: "checkmark.seal").foregroundStyle(.secondary) }
        }
        if let error = summary.error {
          Text(error).foregroundStyle(summary.outcome == "filtered" ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red)).textSelection(.enabled)
        }
        if !summary.missingFields.isEmpty {
          Text("Empty placeholders: \(summary.missingFields.joined(separator: ", "))").foregroundStyle(.orange)
        }
        if let delivery {
          // A request held for its coalescing window has no run yet, only one to come.
          block(
            summary.pendingWindow ? "Scheduled run" : "Prompt sent to the agent",
            delivery["renderedPrompt"]?.string
              ?? (summary.pendingWindow
                ? "Run scheduled when the window closes; no run started yet." : "No run was started for this request."))
          block("Headers", (delivery["headers"]?.object ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.string ?? "")" }.joined(separator: "\n"))
          if let query = delivery["query"]?.string, !query.isEmpty { block("Query", query) }
          let body = delivery["body"]?.string ?? ""
          block(delivery["bodyTruncated"]?.bool == true ? "Body (truncated)" : "Body", body.isEmpty ? "(empty)" : body)
        } else {
          ProgressView().controlSize(.small)
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func block(_ title: String, _ text: String) -> some View {
    GroupBox(title) {
      Text(String(text.prefix(20_000))).font(.callout.monospaced()).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
    }
  }
}
