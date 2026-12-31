import Foundation
import O2Core
import SwiftUI
import T3Kit

/// T3's rules for the list of snooze options (SnoozePresetsSettings.logic.ts).
enum SnoozeRows {
  static let limit = 8
  static let days = ["today", "tomorrow", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

  /// When an option would wake a thread chosen now. Nil for one that has passed for today.
  static func wake(_ preset: JSON, now: Date, calendar: Calendar = .current) -> Date? {
    let choices = SnoozeChoice.list([preset], now: now, calendar: calendar)
    return choices.count > 1 ? choices[0].until : nil
  }

  /// Soonest first, as the menu lists them. Passed ones go last, and ties keep their order.
  static func sorted(_ presets: [JSON], now: Date, calendar: Calendar = .current) -> [JSON] {
    presets.enumerated().sorted { a, b in
      let (first, second) = (wake(a.element, now: now, calendar: calendar), wake(b.element, now: now, calendar: calendar))
      guard first != second else { return a.offset < b.offset }
      guard let first else { return false }
      return second.map { first < $0 } ?? true
    }.map(\.element)
  }

  /// Why an option doesn't show in the menu, if it doesn't.
  static func note(_ index: Int, in presets: [JSON], now: Date, calendar: Calendar = .current) -> String? {
    let minute = { (preset: JSON) in wake(preset, now: now, calendar: calendar).map { Int(($0.timeIntervalSince1970 / 60).rounded(.down)) } }
    guard let own = minute(presets[index]) else { return "Passed for today" }
    let above = presets[..<index]
    if above.contains(presets[index]) { return "Duplicate of an option above" }
    return above.contains { minute($0) == own } ? "Same time as an option above" : nil
  }
}

struct SnoozeSetting: View {
  let targets: [Target]

  var body: some View {
    Setting(
      path: "snoozePresets", title: "Snooze options",
      note: "Choices in every snooze menu, listed soonest first. Weekdays mean the next one after today.", targets: targets, isWide: true
    ) { value, set in
      SnoozeList(presets: value?.array) { set(.array(SnoozeRows.sorted($0, now: .now))) }
    }
  }
}

private struct SnoozeList: View {
  /// Nil when machines differ.
  let presets: [JSON]?
  let save: ([JSON]) -> Void

  var body: some View {
    let list = presets ?? []
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(list.enumerated()), id: \.offset) { index, preset in
        HStack {
          SnoozeRow(preset: preset) { new in save(list.enumerated().map { $0.offset == index ? new : $0.element }) }
          if let note = SnoozeRows.note(index, in: list, now: .now) { Text(note).foregroundStyle(.secondary) }
          Spacer()
          Button("Remove Option", systemImage: "minus.circle") { save(list.enumerated().filter { $0.offset != index }.map(\.element)) }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove Option")
        }
      }
      if presets != nil {
        HStack {
          Menu("Add Option") {
            Button("After a While") { save(list + [["kind": "after", "minutes": 120]]) }
            Button("At a Time") { save(list + [["kind": "at", "day": "tomorrow", "time": "09:00"]]) }
          }
          .fixedSize().disabled(list.count >= SnoozeRows.limit)
          Spacer()
          let menu = SnoozeChoice.list(.array(list), now: .now).map(\.label).joined(separator: " · ")
          Text("Menu now: \(menu)").foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
      }
    }
  }
}

private struct SnoozeRow: View {
  let preset: JSON
  let save: (JSON) -> Void

  var body: some View {
    if preset["kind"]?.string == "after" {
      after
    } else if preset["kind"]?.string == "at" {
      at
    } else {
      Text("Set in a newer version of T3 Code").foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private var after: some View {
    let minutes = preset["minutes"]?.int ?? 60
    let unit = minutes % 1440 == 0 ? 1440 : minutes % 60 == 0 ? 60 : 1
    Text("After")
    DraftField(title: "Amount", value: String(minutes / unit)) { text in
      if let count = Int(text), count > 0 { save(preset.setting("minutes", .number(Double(min(count * unit, 43200))))) }
    }
    .frame(width: 56)
    Picker("Unit", selection: Binding(get: { unit }, set: { save(preset.setting("minutes", .number(Double(min(minutes / unit * $0, 43200))))) })) {
      let one = minutes == unit
      Text(one ? "minute" : "minutes").tag(1)
      Text(one ? "hour" : "hours").tag(60)
      Text(one ? "day" : "days").tag(1440)
    }
    .labelsHidden().fixedSize()
  }

  @ViewBuilder private var at: some View {
    Text("On")
    Picker("Day", selection: Binding(get: { preset["day"]?.string ?? "tomorrow" }, set: { save(preset.setting("day", .string($0))) })) {
      ForEach(SnoozeRows.days, id: \.self) { Text($0.capitalized).tag($0) }
    }
    .labelsHidden().fixedSize()
    Text("at")
    DatePicker("Time", selection: Binding(
      get: {
        let parts = (preset["time"]?.string ?? "09:00").split(separator: ":").compactMap { Int($0) }
        return Calendar.current.date(bySettingHour: parts.first ?? 9, minute: parts.last ?? 0, second: 0, of: .now) ?? .now
      },
      set: { date in
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        save(preset.setting("time", .string(String(format: "%02d:%02d", parts.hour ?? 9, parts.minute ?? 0))))
      }), displayedComponents: .hourAndMinute)
    .labelsHidden().fixedSize()
  }
}
