import AppKit
import O2Core
import SwiftUI
import T3Kit
import UserNotifications

/// Tells about threads: through the Mac's own notifications, with a sound, and with a note in the
/// window. Counts what it posted on the Dock icon.
@Observable final class Notices: NSObject, UNUserNotificationCenterDelegate {
  typealias Mode = NoticeRules.Mode

  /// A note in the window.
  struct Toast: Identifiable, Equatable {
    let ref: Ref
    let title: String
    let thread: String
    let symbol: String
    var id: Ref { ref }
  }

  static let shared = Notices()
  /// Off at first, as in T3: with both apps open everything would be told twice.
  var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "notices") ?? "") ?? .off { didSet { modeChanged() } }
  var onlyWhenNeeded = UserDefaults.standard.bool(forKey: "noticesOnlyWhenNeeded") { didSet { save() } }
  var inApp = UserDefaults.standard.bool(forKey: "noticesInApp") { didSet { if !inApp { toasts = [] }; save() } }
  private(set) var toasts: [Toast] = []
  /// The Mac doesn't let the app notify.
  private(set) var isBlocked = false

  @ObservationIgnored private var gates: [Server.ID: NoticeGate] = [:]
  /// Looks again once a turn has waited out the gate's grace, as nothing else may change.
  @ObservationIgnored private var releases: [Server.ID: Task<Void, Never>] = [:]
  @ObservationIgnored private var waiting: Set<Ref> = [] { didSet { NSApp.dockTile.badgeLabel = waiting.isEmpty ? nil : "\(waiting.count)" } }
  @ObservationIgnored private weak var model: AppModel?
  /// A test run has no front app, so it says which it means.
  @ObservationIgnored private var playsFront = true
  /// There is no notification centre for a program that is not an app bundle, and none in a test.
  private var center: UNUserNotificationCenter? { AppModel.isStudio || Bundle.main.bundleIdentifier == nil ? nil : .current() }

  func start(_ model: AppModel) {
    self.model = model
    center?.delegate = self
    model.onThreads = { [weak self] in self?.look(at: $0) }
    Extensions.app.overlay { ToastStack() }
    if AppModel.isStudio {
      // `notices-inapp:1` turns the note in the window on, `notices-front:0` acts as if another app were in front.
      Extensions.app.studioSteps["notices-inapp"] = { [weak self] value, _, _ in self?.inApp = value != "0" }
      Extensions.app.studioSteps["notices-front"] = { [weak self] value, _, _ in self?.playsFront = value != "0" }
    }
    Task { await checkPermission() }
  }

  private func look(at server: Server) {
    let found = gates[server.id, default: NoticeGate()].observe(server.shell.listed, now: .now)
    releases[server.id]?.cancel()
    releases[server.id] = gates[server.id]?.releaseAt.map { date in
      Task { [weak self, weak server] in
        try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow) + 0.05))
        if !Task.isCancelled, let server { self?.look(at: server) }
      }
    }
    guard mode != .off || inApp else { return }
    for (thread, kind) in found
    where NoticeRules.concerns(
      isSideChat: thread.isSideChat, failed: thread.status == .failed || thread.status == .limited, inScope: isInScope(thread))
    {
      tell(thread, isDone: kind == .done)
    }
  }

  private func isInScope(_ thread: ThreadSummary) -> Bool { model?.shows(thread) ?? true }

  private func tell(_ thread: ThreadSummary, isDone: Bool) {
    let ref = thread.ref
    // A side chat is also on screen as the open tab beside its parent.
    let besideParent = model.map { model in
      thread.isSideChat && model.showsInspector && model.panels.selected?.kind == .thread && model.panels.selected?.value == thread.id
        && model.selectedThread?.id == thread.parentId
    } ?? false
    let moment = NoticeRules.Moment(
      isDone: isDone, appIsActive: AppModel.isStudio ? playsFront : NSApp.isActive,
      isOnScreen: model?.selectedThread?.ref == ref || besideParent,
      isWatched: ThreadWindow.hasKeyboard && NSApp.keyWindow?.title == thread.title)
    let delivery = NoticeRules.delivery(moment, mode: mode, onlyWhenNeeded: onlyWhenNeeded, inApp: inApp)
    if delivery.toast { show(Toast(ref: ref, title: thread.noticeTitle, thread: thread.title, symbol: Self.symbol(thread.status))) }
    // A test run only says what it would have done.
    if AppModel.isStudio {
      let ways = [delivery.sound ? "sound \(Self.sound(isDone: isDone))" : nil, delivery.toast ? "in app" : nil, delivery.banner ? "banner" : nil]
      return print("notice:", thread.noticeTitle, "·", thread.title, "→", ways.compactMap(\.self).joined(separator: ", "))
    }
    // One sound for each of the two kinds. A notification brings its own, which a Focus can silence.
    if delivery.sound, !delivery.banner { NSSound(named: Self.sound(isDone: isDone))?.play() }
    if delivery.banner { post(thread, sounds: delivery.sound) }
  }

  private static func sound(isDone: Bool) -> String { isDone ? "Glass" : "Ping" }

  private static func symbol(_ status: ThreadSummary.Status) -> String {
    switch status {
    case .approval: "hand.raised.fill"
    case .question: "questionmark.bubble.fill"
    case .failed, .limited: "exclamationmark.triangle.fill"
    default: "checkmark.circle.fill"
    }
  }

  private func post(_ thread: ThreadSummary, sounds: Bool) {
    waiting.insert(thread.ref)
    let content = UNMutableNotificationContent()
    content.title = thread.noticeTitle
    content.body = thread.title
    if sounds { content.sound = .default }
    content.threadIdentifier = Self.id(thread.ref)
    content.userInfo = ["server": thread.serverId, "thread": thread.id]
    center?.add(UNNotificationRequest(identifier: Self.id(thread.ref), content: content, trigger: nil))
  }

  // MARK: In the window

  private func show(_ toast: Toast) {
    toasts = Array((toasts.filter { $0.ref != toast.ref } + [toast]).suffix(3))
    AccessibilityNotification.Announcement("\(toast.title): \(toast.thread)").post()
  }

  func dismiss(_ ref: Ref) { toasts.removeAll { $0.ref == ref } }

  func open(_ ref: Ref) {
    dismiss(ref)
    model?.destination = .thread(ref)
  }

  /// What was opened, or left out of the sidebar since, needs no note any more.
  func lookedElsewhere() {
    guard let model else { return }
    toasts.removeAll { toast in
      toast.ref == model.selectedThread?.ref || model.thread(toast.ref).map { !isInScope($0) } ?? true
    }
  }

  /// The person is back: the count has done its job, and what is open needs no notification.
  func appBecameActive() {
    waiting = []
    if let thread = model?.selectedThread?.ref { center?.removeDeliveredNotifications(withIdentifiers: [Self.id(thread)]) }
    Task { await checkPermission() }
  }

  private static func id(_ ref: Ref) -> String { "\(ref.server) \(ref.id)" }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let info = response.notification.request.content.userInfo
    guard let server = info["server"] as? String, let thread = info["thread"] as? String else { return }
    await MainActor.run { model?.destination = .thread(Ref(server: server, id: thread)) }
  }

  // MARK: Permission

  private func modeChanged() {
    save()
    waiting = []
    center?.removeAllDeliveredNotifications()
    guard mode.posts, let center else { return }
    Task {
      _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
      await checkPermission()
    }
  }

  private func save() {
    guard !AppModel.isStudio else { return }
    UserDefaults.standard.set(mode.rawValue, forKey: "notices")
    UserDefaults.standard.set(onlyWhenNeeded, forKey: "noticesOnlyWhenNeeded")
    UserDefaults.standard.set(inApp, forKey: "noticesInApp")
  }

  private func checkPermission() async {
    guard let center else { return }
    isBlocked = await center.notificationSettings().authorizationStatus == .denied
  }
}

/// The notes in the window, under the toolbar on the right, where the Mac puts its own.
private struct ToastStack: View {
  @Environment(AppModel.self) private var model
  private let notices = Notices.shared

  var body: some View {
    VStack(alignment: .trailing, spacing: 8) {
      ForEach(notices.toasts) { toast in
        ToastView(toast: toast).transition(.move(edge: .trailing).combined(with: .opacity))
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    .animation(.snappy(duration: 0.25), value: notices.toasts)
    .onChange(of: model.destination) { notices.lookedElsewhere() }
    .onChange(of: model.filteredProjects.flatMap { $0.map(\.ref) }) { notices.lookedElsewhere() }
  }
}

private struct ToastView: View {
  let toast: Notices.Toast
  @State private var isHovered = false

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: toast.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(toast.title).font(.headline)
        Text(toast.thread).foregroundStyle(.secondary).lineLimit(2)
        Button("Open Thread") { Notices.shared.open(toast.ref) }.controlSize(.small).padding(.top, 4)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button("Close", systemImage: "xmark") { Notices.shared.dismiss(toast.ref) }.labelStyle(.iconOnly).buttonStyle(.borderless)
    }
    .padding(12)
    .frame(width: 300)
    .glassEffect(.regular, in: .rect(cornerRadius: 16))
    .onHover { isHovered = $0 }
    // It leaves by itself, but not from under the pointer.
    .task(id: isHovered) {
      guard !isHovered else { return }
      try? await Task.sleep(for: .seconds(6))
      if !Task.isCancelled { Notices.shared.dismiss(toast.ref) }
    }
  }
}

struct NoticesPane: View {
  @Bindable private var notices = Notices.shared

  var body: some View {
    Form {
      Section {
        Picker(selection: $notices.mode) {
          ForEach(Notices.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
        } label: {
          Text("Notifications")
          Text("When a thread finishes, fails, or needs input or approval while O2 Code is open.")
        }
        Toggle(isOn: $notices.onlyWhenNeeded) {
          Text("Only when a thread needs you")
          Text("Approvals, questions and failures. Finished turns stay quiet.")
        }
        .disabled(notices.mode == .off)
        Toggle(isOn: $notices.inApp) {
          Text("In-app notifications")
          Text("A note in the window when another thread finishes, fails, or needs input or approval while O2 Code is in front.")
        }
      } footer: {
        Text("Kept on this Mac. Threads of projects the sidebar leaves out stay silent.")
      }
      if notices.isBlocked, notices.mode.posts {
        Section {
          LabeledContent("macOS is not letting O2 Code notify you.") {
            Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!) }
          }
        }
      }
    }
    .formStyle(.grouped)
  }
}
