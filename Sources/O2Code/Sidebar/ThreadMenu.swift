import O2Core
import SwiftUI
import T3Kit

/// What can be done with one or more threads, in T3's order.
struct ThreadMenu: View {
  @Environment(AppModel.self) private var model
  let refs: [Ref]

  var body: some View {
    let threads = model.threads(refs)
    let single = refs.count == 1 ? refs.first : nil
    let isBusy = threads.contains { $0.status == .working }
    let pinned = threads.count { $0.pinnedAt != nil }
    if pinned < threads.count {
      Button(several("Pin"), systemImage: "pin") { model.togglePin(refs) }.keyboardShortcut(key("thread.pin"))
    } else {
      Button(several("Unpin"), systemImage: "pin.slash") { model.togglePin(refs) }.keyboardShortcut(key("thread.pin"))
    }
    if threads.allSatisfy({ $0.shelf(at: .now) == .snoozed }) {
      Button(several("Wake"), systemImage: "sun.max") { model.wake(refs) }
    } else {
      Menu(several("Snooze"), systemImage: "clock") { SnoozeItems(refs: refs) }.disabled(!threads.allSatisfy(\.canSnooze))
    }
    if threads.contains(where: { !$0.isSettled }) {
      Button(several("Settle"), systemImage: "checkmark.circle") { model.toggleSettled(refs) }.keyboardShortcut(key("thread.settle"))
    } else {
      Button("Move Back to Active", systemImage: "arrow.uturn.backward") { model.toggleSettled(refs) }.keyboardShortcut(key("thread.settle"))
    }
    if threads.contains(where: \.canBeUnread) { Button("Mark as Unread", systemImage: "circle.badge") { model.markUnread(refs) } }
    Divider()
    if let single { Button("Rename…", systemImage: "pencil") { model.renaming = single } }
    Button(single == nil ? "Regenerate Titles" : "Regenerate Title", systemImage: "sparkles") { model.regenerateTitle(refs) }.disabled(threads.contains(where: \.isRetitling))
    if model.canGroup(refs) { groupItems(threads) }
    if let single, model.canRelocate(single) {
      Button("Move to Project…", systemImage: "folder") { model.relocation = Relocation(single) }.disabled(isBusy)
    }
    if let single, model.canBecomeProject(single) {
      Button("Turn into Project", systemImage: "folder.badge.plus") { model.becomeProject(single) }.disabled(isBusy)
    }
    Divider()
    if let single {
      Button("Open in New Window", systemImage: "macwindow.badge.plus") { ThreadWindow.show(single, model) }
      if let start = Extensions.app.continueElsewhere?(single, model) {
        Button("Continue on Another Machine…", systemImage: "laptopcomputer.and.arrow.down", action: start).disabled(isBusy)
      }
    }
    Button(single == nil ? "Copy Links" : "Copy Link", systemImage: "link") { model.copyLink(refs) }.keyboardShortcut(key("thread.copyReference"))
    if let thread = threads.first, single != nil {
      Menu("Copy Other", systemImage: "doc.on.doc") {
        Button("Thread ID") { model.copy(thread.id) }
        if let branch = thread.branch { Button("Branch") { model.copy(branch) } }
        if let path = thread.worktree ?? model.project(thread.projectRef)?.path { Button("Path") { model.copy(path) } }
      }
    }
    Divider()
    Button(several("Archive"), systemImage: "archivebox") { model.archive(refs) }.disabled(isBusy)
    Button(several("Delete") + "…", systemImage: "trash", role: .destructive) { model.delete(refs) }
  }

  /// "Settle", or "Settle 3 Threads".
  private func several(_ verb: String) -> String { refs.count == 1 ? verb : "\(verb) \(refs.count) Threads" }

  /// The menu bar's shortcuts act on the open thread, so only its menu shows them.
  private func key(_ command: String) -> KeyboardShortcut? {
    guard refs == model.chosen, let shortcut = model.shortcuts[command], let character = shortcut.key.first, shortcut.key.count == 1 else { return nil }
    var modifiers: EventModifiers = []
    if shortcut.modifiers.contains(.command) { modifiers.insert(.command) }
    if shortcut.modifiers.contains(.shift) { modifiers.insert(.shift) }
    if shortcut.modifiers.contains(.option) { modifiers.insert(.option) }
    if shortcut.modifiers.contains(.control) { modifiers.insert(.control) }
    return KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers)
  }

  @ViewBuilder private func groupItems(_ threads: [ThreadSummary]) -> some View {
    let isGrouped = threads.contains { $0.group != nil }
    let shared = threads.first?.group.flatMap { first in threads.allSatisfy { $0.group?.id == first.id } ? first : nil }
    Menu(isGrouped ? "Move to Group" : "Add to Group", systemImage: "square.stack") {
      ForEach(model.openGroups.filter { $0.id != shared?.id }) { group in Button(group.name) { model.setGroup(refs, to: group) } }
      Divider()
      Button("New Group…") { model.naming = GroupNaming(refs: refs) }
    }
    if isGrouped { Button("Remove from Group", systemImage: "square.stack.3d.up.slash") { model.setGroup(refs, to: nil) } }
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

  @State private var name = ""

  func body(content: Content) -> some View {
    content
      .onChange(of: model.naming != nil) { name = "" }
      .alert(
        "New Group",
        isPresented: .init(get: { model.naming != nil }, set: { if !$0 { model.naming = nil } }), presenting: model.naming
      ) { naming in
        TextField("Name", text: $name)
        Button("Create") { model.named(naming, name) }
        Button("Cancel", role: .cancel) {}
      }
      .sheet(item: .init(get: { model.editingGroup }, set: { model.editingGroup = $0 })) { GroupSheet(group: $0) }
      .sheet(item: .init(get: { model.relocation }, set: { model.relocation = $0 })) { MoveToProjectSheet(relocation: $0) }
      .sheet(isPresented: .init(get: { !model.snoozing.isEmpty }, set: { if !$0 { model.snoozing = [] } })) { SnoozeSheet(refs: model.snoozing) }
      .alert(title, isPresented: .init(get: { model.asking != nil }, set: { if !$0 { model.asking = nil } }), presenting: model.asking) { question in
        if question.worktree != nil { Button("Delete Thread and Worktree", role: .destructive) { model.confirmed(question, removingWorktree: true) } }
        Button(question.worktree == nil ? verb(question) : "Delete Thread Only", role: question.kind == .delete ? .destructive : nil) { model.confirmed(question) }
        Button("Cancel", role: .cancel) {}
      } message: { question in
        switch question.kind {
        case .unpin: Text("It goes back among the other threads.")
        case .archive: Text("It leaves the sidebar and search. Settings > Archive has it.")
        case .delete where question.worktree != nil:
          Text("The conversation can't be brought back. It is the only thread in the worktree \((question.worktree! as NSString).abbreviatingWithTildeInPath). Deleting that too also loses changes that aren't committed.")
        case .delete: Text("The conversation can't be brought back. Files stay where they are.")
        }
      }
  }

  private var title: String {
    guard let question = model.asking else { return "" }
    let threads = model.threads(question.refs)
    return threads.count == 1 ? "\(verb(question)) “\(threads[0].title)”?" : "\(verb(question)) \(threads.count) threads?"
  }

  private func verb(_ question: ThreadQuestion) -> String {
    switch question.kind {
    case .unpin: "Unpin"
    case .archive: "Archive"
    case .delete: "Delete"
    }
  }
}

private struct SnoozeSheet: View {
  enum Mode { case date, duration }
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let refs: [Ref]
  @State private var mode = Mode.date
  /// The next full quarter that is at least an hour away.
  @State private var date = Date(timeIntervalSinceReferenceDate: ((Date.now.timeIntervalSinceReferenceDate + 3600) / 900).rounded(.up) * 900)
  @State private var amount = 1.0
  @State private var unit = Calendar.Component.hour

  private var wake: Date? {
    guard mode == .duration else { return date > .now ? date : nil }
    guard amount > 0 else { return nil }
    return .now + amount * (unit == .minute ? 60 : unit == .hour ? 3600 : 86_400)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(refs.count == 1 ? "Snooze Thread" : "Snooze \(refs.count) Threads").font(.headline)
      Picker("Until", selection: $mode) {
        Text("Date and Time").tag(Mode.date)
        Text("Duration").tag(Mode.duration)
      }
      .pickerStyle(.segmented).labelsHidden()
      if mode == .date {
        HStack(alignment: .top, spacing: 20) {
          DatePicker("Date", selection: $date, in: Date.now..., displayedComponents: [.date]).datePickerStyle(.graphical).labelsHidden()
          VStack(alignment: .leading, spacing: 10) {
            DatePicker("Time", selection: $date, displayedComponents: [.hourAndMinute]).fixedSize()
            if let wake {
              Text("Until \(wake.formatted(.dateTime.weekday(.wide).day().month().hour().minute()))").foregroundStyle(.secondary)
            } else {
              Text("This is in the past").foregroundStyle(.secondary)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      } else {
        HStack {
          TextField("Amount", value: $amount, format: .number).multilineTextAlignment(.trailing).frame(width: 60).labelsHidden()
          Stepper("Amount", value: $amount, in: 1...999).labelsHidden()
          Picker("Unit", selection: $unit) {
            Text("Minutes").tag(Calendar.Component.minute)
            Text("Hours").tag(Calendar.Component.hour)
            Text("Days").tag(Calendar.Component.day)
          }
          .labelsHidden().fixedSize()
        }
        if let wake { Text("Until \(wake.formatted(.dateTime.weekday(.wide).day().month().hour().minute()))").foregroundStyle(.secondary) }
      }
      HStack {
        Button("Edit Snooze Choices…") {
          dismiss()
          (model.settingsPane, model.foundSetting) = ("threads", "snoozePresets")
          model.destination = .settings
        }
        Spacer(minLength: 24)
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Snooze") {
          if let wake { model.snooze(refs, until: wake) }
          dismiss()
        }
        .keyboardShortcut(.defaultAction).disabled(wake == nil)
      }
    }
    .padding(20).fixedSize()
  }
}
