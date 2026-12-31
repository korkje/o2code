import O2Core
import SwiftUI
import T3Kit

/// What can be done with one or more threads, in T3's order.
struct ThreadMenu: View {
  @Environment(AppModel.self) private var model
  let refs: [Ref]

  var body: some View {
    let threads = model.threads(refs)
    if threads.contains(where: { $0.pinnedAt == nil }) {
      Button("Pin", systemImage: "pin") { model.togglePin(refs) }
    } else {
      Button("Unpin", systemImage: "pin.slash") { model.togglePin(refs) }
    }
    if threads.allSatisfy({ $0.shelf(at: .now) == .snoozed }) {
      Button("Wake", systemImage: "sun.max") { model.wake(refs) }
    } else {
      Menu("Snooze", systemImage: "moon.zzz") { SnoozeItems(refs: refs) }.disabled(!threads.allSatisfy(\.canSnooze))
    }
    if threads.contains(where: { !$0.isSettled }) {
      Button("Settle", systemImage: "checkmark.circle") { model.toggleSettled(refs) }
    } else {
      Button("Move Back to Active", systemImage: "tray.and.arrow.up") { model.toggleSettled(refs) }
    }
    if threads.contains(where: \.canBeUnread) { Button("Mark as Unread", systemImage: "circle.badge") { model.markUnread(refs) } }
    Divider()
    if let ref = refs.first, refs.count == 1 { Button("Rename…", systemImage: "pencil") { model.renaming = ref } }
    if let ref = refs.first, refs.count == 1 { Button("Open in New Window", systemImage: "macwindow.badge.plus") { ThreadWindow.show(ref, model) } }
    Button("Regenerate Title", systemImage: "sparkles") { model.regenerateTitle(refs) }.disabled(threads.contains(where: \.isRetitling))
    Divider()
    Button("Copy Link", systemImage: "link") { model.copyLink(refs) }
    if let thread = threads.first, threads.count == 1 {
      Menu("Copy Other", systemImage: "doc.on.doc") {
        Button("Thread ID") { model.copy(thread.id) }
        if let branch = thread.branch { Button("Branch") { model.copy(branch) } }
        if let path = thread.worktree ?? model.project(thread.projectRef)?.path { Button("Path") { model.copy(path) } }
      }
    }
    Divider()
    Button("Archive", systemImage: "archivebox") { model.archive(refs) }.disabled(threads.contains { $0.status == .working })
    Button("Delete…", systemImage: "trash", role: .destructive) { model.deleting = refs }
  }
}

/// The person's own choices, as set in T3.
struct SnoozeItems: View {
  @Environment(AppModel.self) private var model
  let refs: [Ref]

  var body: some View {
    let presets = model.server(refs.first?.server)?.settings["snoozePresets"]
    ForEach(SnoozeChoice.list(presets, now: .now)) { choice in
      Button {
        model.snooze(refs, until: choice.wake(from: .now))
      } label: {
        Text(choice.label)
        if !choice.time.isEmpty { Text(choice.time) }
      }
    }
    Divider()
    Button("Custom…") { model.snoozing = refs }
  }
}

/// The questions some actions ask first.
struct ThreadQuestions: ViewModifier {
  @Environment(AppModel.self) private var model

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: .init(get: { !model.snoozing.isEmpty }, set: { if !$0 { model.snoozing = [] } })) { SnoozeSheet(refs: model.snoozing) }
      .alert(title, isPresented: .init(get: { !model.deleting.isEmpty }, set: { if !$0 { model.deleting = [] } })) {
        let refs = model.deleting
        Button("Delete", role: .destructive) { model.delete(refs) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The conversation can't be brought back. Files stay where they are.")
      }
  }

  private var title: String {
    let threads = model.threads(model.deleting)
    return threads.count == 1 ? "Delete “\(threads[0].title)”?" : "Delete \(threads.count) threads?"
  }
}

private struct SnoozeSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let refs: [Ref]
  @State private var date = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now + 86_400) ?? .now + 86_400

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(refs.count == 1 ? "Snooze until" : "Snooze \(refs.count) threads until").font(.headline)
      DatePicker("Date", selection: $date, in: Date.now..., displayedComponents: [.date]).datePickerStyle(.graphical).labelsHidden()
      DatePicker("Time", selection: $date, displayedComponents: [.hourAndMinute])
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Snooze") {
          model.snooze(refs, until: date)
          dismiss()
        }
        .keyboardShortcut(.defaultAction).disabled(date <= .now)
      }
    }
    .padding(20).fixedSize()
  }
}
