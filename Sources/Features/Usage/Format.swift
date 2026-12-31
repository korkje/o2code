import Foundation
import T3Kit

// T3's `usageFormat`: how usage figures, days and hours read, and what window to ask for.

enum Format {
  private static let english = Locale(identifier: "en_US")

  static func usd(_ value: Double) -> String { value.formatted(.currency(code: "USD").locale(english)) }

  static func count(_ value: Double) -> String { value.rounded().formatted(.number.precision(.fractionLength(0)).locale(english)) }
  static func count(_ value: Int) -> String { count(Double(value)) }

  static func tokens(_ value: Double) -> String {
    if abs(value.rounded()) < 1000 { return String(Int(value.rounded())) }
    let suffixes = ["K", "M", "B", "T"]
    var unit = 0
    // The unit is chosen after rounding, so 999,999 reads 1M rather than 1000K.
    while abs(value) / pow(1000, Double(unit + 1)) >= 999.5, unit < suffixes.count - 1 { unit += 1 }
    let magnitude = abs(value) / pow(1000, Double(unit + 1))
    let digits = magnitude >= 100 ? 0 : magnitude >= 10 ? 1 : 2
    // Rounds the count itself half up, since formatting a fraction rounds its binary value.
    let rounded = (abs(value) / pow(10, Double(3 * (unit + 1) - digits))).rounded() / pow(10, Double(digits))
    var text = String(format: "%.\(digits)f", value < 0 ? -rounded : rounded)
    if digits > 0, text.hasSuffix("." + String(repeating: "0", count: digits)) { text.removeLast(digits + 1) }
    return text + suffixes[unit]
  }

  static func tokens(_ value: Int) -> String { tokens(Double(value)) }

  static func percent(_ share: Double, digits: Int = 1) -> String {
    func text(_ percent: Double) -> String { String(format: "%.\(digits)f%%", percent) }
    let percent = share * 100
    let smallest = pow(10, -Double(digits))
    if percent > 0, percent < smallest { return "<\(text(smallest))" }
    // A share short of the whole must not round up to 100%.
    if percent < 100, percent > 100 - smallest { return ">\(text(100 - smallest))" }
    return text(percent)
  }

  static func day(_ day: String) -> String {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    guard parts.count == 3, (1...12).contains(parts[1]) else { return day }
    return "\(months[parts[1] - 1]) \(parts[2])"
  }

  private static var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }

  private static func date(ofDay day: String) -> Date? {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    return utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }

  private static func dayText(_ date: Date, _ zone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }

  static func days(from since: String, through until: String) -> [String] {
    guard var cursor = date(ofDay: since), let end = date(ofDay: until), end >= cursor else { return [] }
    var days: [String] = []
    while cursor <= end {
      days.append(dayText(cursor, .gmt))
      cursor = cursor.addingTimeInterval(86_400)
    }
    return days
  }

  /// The start of each hour of a window, as the server names them.
  static func hourStarts(from since: String, until: String) -> [String] {
    guard var cursor = JSON.parseDate(since), let end = JSON.parseDate(until), end > cursor else { return [] }
    var starts: [String] = []
    while cursor < end {
      starts.append(JSON.date(cursor).string!)
      cursor = cursor.addingTimeInterval(3600)
    }
    return starts
  }

  /// Whether this Mac shows the time of day with AM and PM.
  static var hour12: Bool { DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") ?? true }

  private static func formatter(_ pattern: String, _ zone: TimeZone) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    formatter.dateFormat = pattern
    return formatter
  }

  /// An hour that comes twice when the clocks go back is told apart by its zone name.
  static func hour(_ start: String, zone: TimeZone = .current, hour12: Bool = Format.hour12) -> String {
    guard let instant = JSON.parseDate(start) else { return start }
    let wall = formatter("yyyy-MM-dd HH", zone)
    let name = wall.string(from: instant)
    let repeated = [-3600.0, 3600].contains { wall.string(from: instant.addingTimeInterval($0)) == name }
    let pattern = hour12 ? "h a" : "HH':00'"
    return formatter(repeated ? "\(pattern) z" : pattern, zone).string(from: instant)
  }

  static func dateHour(_ start: String, zone: TimeZone = .current, hour12: Bool = Format.hour12) -> String {
    guard let instant = JSON.parseDate(start) else { return start }
    return formatter(hour12 ? "MMM d, h a" : "MMM d, HH':00'", zone).string(from: instant)
  }

  static func relativeHour(_ start: String, to reference: String, zone: TimeZone = .current, hour12: Bool = Format.hour12) -> String {
    guard let instant = JSON.parseDate(start), let now = JSON.parseDate(reference),
      let then = date(ofDay: dayText(instant, zone)), let today = date(ofDay: dayText(now, zone))
    else { return dateHour(start, zone: zone, hour12: hour12) }
    switch Int((today.timeIntervalSince(then) / 86_400).rounded()) {
    case 0: return "\(hour(start, zone: zone, hour12: hour12)) today"
    case 1: return "\(hour(start, zone: zone, hour12: hour12)) yesterday"
    default: return dateHour(start, zone: zone, hour12: hour12)
    }
  }

  /// A 24-hour window across spring forward opens and closes on the same hour, so those two get dates.
  static func breakdownHour(_ start: String, in hours: [String], zone: TimeZone = .current, hour12: Bool = Format.hour12) -> String {
    let label = { (value: String) in hour(value, zone: zone, hour12: hour12) }
    if let first = hours.first, let last = hours.last, first != last, label(first) == label(last), start == first || start == last {
      return dateHour(start, zone: zone, hour12: hour12)
    }
    return label(start)
  }

  private static func malformed(_ count: Int) -> String {
    "\(count) malformed or inconsistent usage record\(count == 1 ? " was" : "s were") skipped; usage may be incomplete."
  }

  /// What the folders say went wrong while they were read.
  static func sourceMessages(_ sources: [Source]) -> [String] {
    let key = Merge.identity(sources.map(\.fingerprint))
    var messages: [String] = []
    var skipped: [String: Int] = [:]
    for source in sources {
      guard
        source.status == .partial || source.status == .failed || source.fingerprint.provider == .cursor
          || (source.status == .missing && source.malformed > 0)
      else { continue }
      var message = source.message ?? ""
      if source.malformed > 0 {
        let folder = key(source.fingerprint)
        skipped[folder] = max(skipped[folder] ?? 0, source.malformed)
        // The server also ends its message with this warning; a read failure before it stays.
        let warning = "\(source.malformed) malformed or inconsistent usage record(s) were skipped; usage may be incomplete."
        if message.hasSuffix(warning) { message = String(message.dropLast(warning.count)).trimmingCharacters(in: .whitespaces) }
      }
      if !message.isEmpty, !messages.contains(message) { messages.append(message) }
    }
    let total = skipped.values.reduce(0, +)
    if total > 0 { messages.append(malformed(total)) }
    return messages
  }
}

enum Metric: String, CaseIterable {
  case cost, tokens, limits

  var label: String { rawValue.capitalized }
}

enum Period: Int, CaseIterable {
  case day = 1, week = 7, month = 30, quarter = 90

  var label: String { self == .day ? "Past 24h" : "\(rawValue) days" }
  /// The end of T3's command id, `usage.period.*`.
  var name: String { String(describing: self) }
}

/// The days, or the last twenty-four hours, one request covers.
struct Window: Equatable {
  var sinceDay: String
  var untilDay: String
  var timeZone: String
  var sinceTime: String?
  var untilTime: String?

  var hourly: Bool { sinceTime != nil }

  init(_ period: Period, now: Date = .now, zone: TimeZone = .current) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    func day(_ date: Date) -> String {
      let parts = calendar.dateComponents([.year, .month, .day], from: date)
      return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
    timeZone = zone.identifier
    untilDay = day(now)
    if period == .day {
      let until = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.down) * 60)
      let since = until.addingTimeInterval(-86_400)
      sinceDay = day(since)
      untilDay = day(until)
      sinceTime = JSON.date(since).string
      untilTime = JSON.date(until).string
    } else {
      // Calendar days, since a day is not always 24 hours.
      sinceDay = day(calendar.date(byAdding: .day, value: 1 - period.rawValue, to: calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now)!)!)
    }
  }

  var input: [String: JSON] {
    var input: [String: JSON] = [
      "sinceDay": .string(sinceDay), "untilDay": .string(untilDay), "timeZone": .string(timeZone),
      "resolution": hourly ? "hour" : "day",
    ]
    if let sinceTime { input["sinceTime"] = .string(sinceTime) }
    if let untilTime { input["untilTime"] = .string(untilTime) }
    return input
  }

  var label: String { "\(Format.day(sinceDay)) to \(Format.day(untilDay))" }
}
