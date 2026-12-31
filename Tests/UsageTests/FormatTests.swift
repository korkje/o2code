import Foundation
import Testing

@testable import Usage

// The cases of T3's usageFormat.test.ts.

@Suite struct FormatTests {
  @Test func combinesSkippedRecordsIntoOneWarning() {
    func malformed(_ count: Int, _ provider: Provider, _ path: String) -> Source {
      Source(
        fingerprint: Fingerprint(hostId: "demo-host", provider: provider, path: path, volumeId: "demo-volume"), status: .partial,
        malformed: count, message: "\(count) malformed or inconsistent usage record(s) were skipped; usage may be incomplete.")
    }
    #expect(
      Format.sourceMessages([malformed(1, .codex, "/demo/codex"), malformed(11, .claude, "/demo/claude")])
        == ["12 malformed or inconsistent usage records were skipped; usage may be incomplete."])
  }

  @Test func formatsTokens() {
    #expect([1_500, 1_250_000, 12_300, 999_999].map { Format.tokens($0) } == ["1.50K", "1.25M", "12.3K", "1M"])
    #expect(
      [2_665, 2_675, 10_350, 100_500, 10_350_000, 999_500, -10_350].map { Format.tokens($0) }
        == ["2.67K", "2.68K", "10.4K", "101K", "10.4M", "1M", "-10.4K"])
    #expect(Format.tokens(999) == "999")
  }

  @Test func formatsMoneyAndShares() {
    #expect(Format.usd(1234.5) == "$1,234.50")
    #expect(Format.count(12_345.6) == "12,346")
    #expect(Format.percent(0.4213) == "42.1%")
    #expect(Format.percent(0.0001) == "<0.1%")
    #expect(Format.percent(0.99999) == ">99.9%")
    #expect(Format.percent(1) == "100.0%")
    #expect(Format.day("2026-08-01") == "Aug 1")
  }

  @Test func buildsAMinuteAlignedDayAndCalendarWindows() throws {
    let now = try #require(ISO8601DateFormatter().date(from: "2026-08-11T12:37:42Z"))
    let day = Window(.day, now: now, zone: .gmt)
    #expect(day.sinceTime == "2026-08-10T12:37:00.000Z")
    #expect(day.untilTime == "2026-08-11T12:37:00.000Z")
    #expect(day.sinceDay == "2026-08-10")
    #expect(day.untilDay == "2026-08-11")
    #expect(day.input["resolution"] == "hour")
    let week = Window(.week, now: now, zone: .gmt)
    #expect(week.sinceDay == "2026-08-05")
    #expect(week.sinceTime == nil)
    #expect(Window(.week, now: now, zone: .gmt).label == "Aug 5 to Aug 11")
    #expect(Format.days(from: "2026-02-27", through: "2026-03-02") == ["2026-02-27", "2026-02-28", "2026-03-01", "2026-03-02"])
    #expect(Format.hourStarts(from: day.sinceTime!, until: day.untilTime!).count == 24)
  }

  @Test func namesHours() throws {
    let angeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
    #expect(Format.relativeHour("2026-08-11T00:00:00Z", to: "2026-08-11T08:00:00Z", zone: angeles, hour12: true) == "5 PM yesterday")
    #expect(Format.hour("2026-08-11T00:00:00Z", zone: angeles, hour12: false) == "17:00")
    // The clocks go back, so 1 AM comes twice.
    #expect(Format.hour("2026-11-01T08:00:00Z", zone: angeles, hour12: true) == "1 AM PDT")
    #expect(Format.hour("2026-11-01T09:00:00Z", zone: angeles, hour12: true) == "1 AM PST")
  }

  @Test func datesTheEndsOfAWindowThatShareAnHour() throws {
    let angeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let hours = Format.hourStarts(from: "2026-03-07T12:00:00Z", until: "2026-03-08T12:00:00Z")
    let shifted = hours + ["2026-03-08T11:00:00.000Z"]
    #expect(Format.breakdownHour(hours[1], in: shifted, zone: angeles, hour12: true) == "5 AM")
    #expect(Format.breakdownHour(shifted.last!, in: [shifted.last!, shifted.last!], zone: angeles, hour12: true) == "4 AM")
  }
}
