/// When a moment is worth a sound, a notification or a note in the window, as T3 Code decides it
/// (ThreadNotificationCoordinator.tsx). Plain values only, so it can be checked on its own.
nonisolated enum NoticeRules {
  /// The names stay what earlier versions saved: `quiet` is T3's "Notifications only".
  enum Mode: String, CaseIterable, Sendable {
    case off, quiet, soundOnly, sound

    var posts: Bool { self == .quiet || self == .sound }
    var plays: Bool { self == .soundOnly || self == .sound }

    var title: String {
      switch self {
      case .off: "Off"
      case .quiet: "Notifications Only"
      case .soundOnly: "Sound Only"
      case .sound: "Notifications with Sound"
      }
    }
  }

  struct Delivery: Equatable, Sendable {
    var sound = false
    /// A note inside the window, for someone who is looking at the app but not at this thread.
    var toast = false
    /// The Mac's own notification, for someone who is elsewhere.
    var banner = false
  }

  struct Moment: Sendable {
    /// The turn finished; otherwise the thread needs the person.
    var isDone = false
    var appIsActive = false
    var isOnScreen = false
    /// The thread has a window of its own, and that one has the keyboard.
    var isWatched = false
  }

  static func delivery(_ moment: Moment, mode: Mode, onlyWhenNeeded: Bool, inApp: Bool) -> Delivery {
    // "Only when needed" quiets sounds and notifications for finished turns. The note in the app has its own switch.
    let mode = moment.isDone && onlyWhenNeeded ? .off : mode
    var delivery = Delivery(sound: mode.plays)
    if moment.isWatched { return delivery }
    if inApp, moment.appIsActive, !moment.isOnScreen {
      delivery.toast = true
    } else {
      delivery.banner = mode.posts && !moment.appIsActive
    }
    return delivery
  }

  /// A side chat speaks up only when it fails or runs out of usage: what it asks shows on its parent,
  /// which tells about it. Threads of projects the sidebar leaves out stay silent.
  static func concerns(isSideChat: Bool, failed: Bool, inScope: Bool) -> Bool {
    inScope && (!isSideChat || failed)
  }
}
