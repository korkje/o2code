import AppKit
import O2Core
import SwiftUI
import T3Kit
import UserNotifications

/// Tells about threads through the Mac's own notifications, and counts them on the Dock icon.
@Observable final class Notices: NSObject, UNUserNotificationCenterDelegate {
  enum Mode: String, CaseIterable { case off, quiet, sound }

  static let shared = Notices()
  /// Off at first, as in T3: with both apps open everything would be told twice.
  var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "notices") ?? "") ?? .off { didSet { modeChanged() } }
  var onlyWhenNeeded = UserDefaults.standard.bool(forKey: "noticesOnlyWhenNeeded") { didSet { save() } }
  /// The Mac doesn't let the app notify.
  private(set) var isBlocked = false

  @ObservationIgnored private var gates: [Server.ID: NoticeGate] = [:]
  @ObservationIgnored private var waiting: Set<Ref> = [] { didSet { NSApp.dockTile.badgeLabel = waiting.isEmpty ? nil : "\(waiting.count)" } }
  @ObservationIgnored private weak var model: AppModel?
  /// There is no notification centre for a program that is not an app bundle, and none in a test.
  private var center: UNUserNotificationCenter? { AppModel.isStudio || Bundle.main.bundleIdentifier == nil ? nil : .current() }

  func start(_ model: AppModel) {
    self.model = model
    center?.delegate = self
    model.onThreads = { [weak self] in self?.look(at: $0) }
    Task { await checkPermission() }
  }

  private func look(at server: Server) {
    let found = gates[server.id, default: NoticeGate()].observe(server.shell.listed, now: .now)
    for (thread, kind) in found where mode != .off && !(kind == .done && onlyWhenNeeded) { tell(thread) }
  }

  private func tell(_ thread: ThreadSummary) {
    if AppModel.isStudio { return print("notice:", thread.noticeTitle, "·", thread.title) }
    // Someone looking at the app sees it in the list.
    guard !NSApp.isActive else { return }
    waiting.insert(thread.ref)
    let content = UNMutableNotificationContent()
    content.title = thread.noticeTitle
    content.body = thread.title
    content.threadIdentifier = Self.id(thread.ref)
    content.userInfo = ["server": thread.serverId, "thread": thread.id]
    if mode == .sound { content.sound = .default }
    center?.add(UNNotificationRequest(identifier: Self.id(thread.ref), content: content, trigger: nil))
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
    guard mode != .off, let center else { return }
    Task {
      _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
      await checkPermission()
    }
  }

  private func save() {
    guard !AppModel.isStudio else { return }
    UserDefaults.standard.set(mode.rawValue, forKey: "notices")
    UserDefaults.standard.set(onlyWhenNeeded, forKey: "noticesOnlyWhenNeeded")
  }

  private func checkPermission() async {
    guard let center else { return }
    isBlocked = await center.notificationSettings().authorizationStatus == .denied
  }
}

struct NoticesPane: View {
  @Bindable private var notices = Notices.shared

  var body: some View {
    Form {
      Section {
        Picker("Notifications", selection: $notices.mode) {
          Text("Off").tag(Notices.Mode.off)
          Text("On").tag(Notices.Mode.quiet)
          Text("On, with Sound").tag(Notices.Mode.sound)
        }
        Toggle("Only when a thread needs me", isOn: $notices.onlyWhenNeeded).disabled(notices.mode == .off)
      } footer: {
        Text("Tells when a thread is done, asks something or stops, while another app is in front.")
      }
      if notices.isBlocked, notices.mode != .off {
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
