import O2Core
import SwiftUI
import T3Kit

/// The row in the details card, beside the machine the thread runs on.
struct MoveRow: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary

  var body: some View {
    let store = HandoffStore.shared
    let ref = thread.ref
    if model.servers.count > 1, let server = model.server(thread.serverId), store.offersLinks(server) {
      let departure = thread.departure
      if let departure, departure.state == .departed {
        let there = store.destination(departure, in: model)
        Button { Task { await store.open(departure, from: ref, in: model) } } label: {
          row("Continues on \(departure.label)", "arrow.up.forward.app")
        }
        .disabled(there == nil)
        .help(there == nil ? "Connect to \(departure.label) under Settings to open it there" : "Open it on \(departure.label)")
      } else if let departure, departure.state != .failed {
        let text = departure.state == .pending ? "Moves to \(departure.label) after this turn" : "Moving to \(departure.label)…"
        row(text, "laptopcomputer.and.arrow.down").padding(.horizontal, 8).padding(.vertical, 5)
      } else {
        let refusal = store.jobs[ref] != nil ? "The thread is being moved." : Rules.refusal(thread.id, thread.moveFacts)
        let isOff = refusal != nil || server.status != .online
        Button { store.ask(ref) } label: { row("Continue on Another Machine…", "laptopcomputer.and.arrow.down") }
          .disabled(isOff)
          .help(refusal ?? "")
      }
    }
  }

  private func row(_ title: String, _ symbol: String) -> some View {
    Label(title, systemImage: symbol).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Always there, unseen: the sheet, and going along when the open thread has moved.
struct HandoffBackground: View {
  @Environment(AppModel.self) private var model

  private struct Watched: Equatable {
    var thread: Ref?
    var isLoaded = false
    var departure: Departure?
  }

  var body: some View {
    @Bindable var store = HandoffStore.shared
    let open = model.openThread?.id
    let watched = Watched(
      thread: open, isLoaded: open.flatMap { model.server($0.server)?.shell.isLoaded } ?? false, departure: open.flatMap(model.thread)?.departure)
    Color.clear.frame(width: 0, height: 0)
      .onChange(of: watched) { old, new in
        // Only a move seen to finish takes the person along. Opening the old copy later leaves them there.
        guard let thread = new.thread, old.thread == thread, old.isLoaded, old.departure?.state != .departed, let departure = new.departure,
          departure.state == .departed
        else { return }
        Task { await store.open(departure, from: thread, in: model) }
      }
      .sheet(item: $store.sheet) { MoveSheet(form: $0).environment(model) }
      .background {
        ForEach(model.servers) { server in
          Color.clear.task(id: "\(server.connection.map(ObjectIdentifier.init).debugDescription) \(server.status == .online)") {
            await store.readPolicy(server)
          }
        }
      }
  }
}
