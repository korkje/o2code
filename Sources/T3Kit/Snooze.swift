import Foundation

/// One line of the snooze menu, from the person's own choices on the server. Wording and rules are T3's.
public struct SnoozeChoice: Identifiable, Hashable, Sendable {
  public let id: String
  /// "In 3 hours", "Tomorrow".
  public let label: String
  /// "09:00", "Mon 09:00". Empty when it never ends.
  public let time: String
  public let until: Date
  /// Counted from now rather than at a set time.
  private let minutes: Int?

  /// A wake so far out it never comes.
  public static let never = JSON.parseDate("9999-12-31T23:59:59.000Z")!
  public static func isForever(_ date: Date) -> Bool { date >= never }

  /// When to wake if chosen now. A menu that stood open a while still means three hours from the click.
  public func wake(from now: Date) -> Date { minutes.map { now.addingTimeInterval(Double($0) * 60) } ?? until }

  /// The menu, soonest first. `presets` is `snoozePresets` from the server's settings.
  public static func list(_ presets: JSON?, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> [SnoozeChoice] {
    var seen = Set<Int>()
    let choices = (presets?.array ?? standard).compactMap { choice($0, now, calendar, locale) }
      .enumerated().sorted { (minute($0.element.until), $0.offset) < (minute($1.element.until), $1.offset) }.map(\.element)
      .filter { seen.insert(minute($0.until)).inserted }
    return choices + [SnoozeChoice(id: "indefinite", label: "Indefinitely", time: "", until: never, minutes: nil)]
  }

  private static func minute(_ date: Date) -> Int { Int((date.timeIntervalSince1970 / 60).rounded(.down)) }

  private static let standard: [JSON] = [
    ["kind": "after", "minutes": 60], ["kind": "after", "minutes": 180], ["kind": "at", "day": "today", "time": "18:00"],
    ["kind": "at", "day": "tomorrow", "time": "09:00"], ["kind": "at", "day": "monday", "time": "09:00"],
  ]
  private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

  private static func choice(_ preset: JSON, _ now: Date, _ calendar: Calendar, _ locale: Locale) -> SnoozeChoice? {
    let id: String, label: String, wake: Date
    var namesDay = false
    let minutes = preset["minutes"]?.int
    if preset["kind"]?.string == "after", let minutes, minutes > 0 {
      let (count, unit) = minutes % 1440 == 0 ? (minutes / 1440, "day") : minutes % 60 == 0 ? (minutes / 60, "hour") : (minutes, "minute")
      id = "after:\(minutes)"
      label = "In \(count) \(unit)\(count == 1 ? "" : "s")"
      wake = now.addingTimeInterval(Double(minutes) * 60)
    } else if preset["kind"]?.string == "at", let day = preset["day"]?.string, let time = preset["time"]?.string {
      let parts = time.split(separator: ":").compactMap { Int($0) }
      guard parts.count == 2 else { return nil }
      let days: Int
      switch day {
      case "today": days = 0
      case "tomorrow": days = 1
      default:
        guard let weekday = weekdays.firstIndex(of: day) else { return nil }
        let gap = (weekday - (calendar.component(.weekday, from: now) - 1) + 7) % 7
        days = gap == 0 ? 7 : gap
      }
      guard let date = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)),
        let at = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: date), at > now
      else { return nil }
      wake = at
      id = "at:\(day):\(time)"
      switch days {
      case 0: label = parts[0] < 12 ? "This morning" : parts[0] < 17 ? "This afternoon" : "This evening"
      case 1: label = "Tomorrow"
      default: label = day == "monday" ? "Next week" : (days == 7 ? "Next " : "") + day.capitalized
      }
      namesDay = !(days > 1 && day == "monday")
    } else {
      return nil
    }
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute()
    var time = wake.formatted(style)
    if !namesDay, !calendar.isDate(wake, inSameDayAs: now) {
      // A weekday alone is ambiguous a week or more out.
      let isNear = calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: now)).map { wake < $0 } ?? true
      style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
      time = wake.formatted(isNear ? style.weekday(.abbreviated) : style.month(.abbreviated).day()) + " " + time
    }
    return SnoozeChoice(id: id, label: label, time: time, until: wake, minutes: preset["kind"]?.string == "after" ? minutes : nil)
  }

  /// How long a snoozed thread still sleeps: "5m", "3h", "2d" or "∞".
  public static func remaining(until wake: Date, now: Date) -> String {
    if isForever(wake) { return "∞" }
    let minutes = minute(wake) - minute(now)
    return switch minutes {
    case ..<0: "now"
    case ..<60: "\(max(1, minutes))m"
    case ..<1440: "\((minutes + 59) / 60)h"
    default: "\((minutes + 1439) / 1440)d"
    }
  }
}
