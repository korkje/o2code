import Foundation
import T3Kit
import Testing

@testable import Preferences

/// The cases of T3's settingsSearch.test.ts, on its own made-up entries.
struct SearchTests {
  private let entries = [
    Entry(id: "word-wrap", title: "Word wrap", pane: "general", section: "General", terms: "long lines in code previews"),
    Entry(id: "network-access", title: "Network access", pane: "access", section: "Sharing", terms: "remote pairing backend"),
    Entry(id: "providers", title: "Providers", pane: "providers", section: "Providers", terms: "claude codex agents"),
    Entry(id: "provider-updates", title: "Update checks", pane: "general", section: "General"),
    Entry(id: "automatic-updates", title: "Automatic updates", pane: "general", section: "General"),
  ]

  @Test(arguments: [
    ("word", "word-wrap"), ("network", "network-access"), ("sharing", "network-access"), ("claude", "providers"), ("long lines", "word-wrap"),
    ("pairing remote", "network-access"),
  ])
  func matchesTitlesSectionsAndTerms(query: String, id: String) {
    #expect(Search.results(query, in: entries).map(\.id) == [id])
  }

  @Test func ranksTheTitleFirst() {
    #expect(Search.results("update", in: entries).first?.id == "provider-updates")
    #expect(Search.results("  ", in: entries).isEmpty)
  }

  @Test func everySectionNamesSettingsTheSearchKnows() {
    let known = Set(Search.entries.map(\.id))
    #expect(Search.sections.values.joined().filter { !known.contains($0) } == [])
    #expect(Search.results("fallback", in: Search.entries).first?.id == "fallbackModelSelection")
  }
}

/// T3's rules in SnoozePresetsSettings.logic.ts.
struct SnoozeRowsTests {
  private let calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()
  /// A Wednesday at 19:00.
  private let now = JSON.parseDate("2026-06-10T19:00:00.000Z")!
  private let hour: JSON = ["kind": "after", "minutes": 60]
  private let evening: JSON = ["kind": "at", "day": "today", "time": "18:00"]
  private let morning: JSON = ["kind": "at", "day": "tomorrow", "time": "09:00"]

  @Test func listsSoonestFirstAndPassedOnesLast() {
    #expect(SnoozeRows.sorted([evening, morning, hour], now: now, calendar: calendar) == [hour, morning, evening])
  }

  @Test func saysWhyAnOptionIsNotInTheMenu() {
    let same: JSON = ["kind": "at", "day": "thursday", "time": "09:00"]
    let list = [hour, evening, hour, morning, same]
    let notes = list.indices.map { SnoozeRows.note($0, in: list, now: now, calendar: calendar) }
    #expect(notes == [nil, "Passed for today", "Duplicate of an option above", nil, "Same time as an option above"])
  }
}

struct ProjectRulesTests {
  /// The cases of T3's projectScripts.test.ts.
  @Test func slugifiesAndDedupesActionIds() {
    #expect(Actions.nextId("Run Tests", taken: []) == "run-tests")
    #expect(Actions.nextId("Run Tests", taken: ["run-tests"]) == "run-tests-2")
    #expect(Actions.nextId("!!!", taken: []) == "script")
    let long = String(repeating: "a", count: 40)
    #expect(Actions.nextId(long, taken: [String(long.prefix(24))]).count == 24)
  }

  @Test func theSetupAndSettleRolesMoveToTheActionThatClaimsThem() {
    let holder: JSON = ["id": "holder", "runOnWorktreeCreate": true, "runOnSettle": true]
    let next: JSON = ["id": "next", "runOnWorktreeCreate": false, "runOnSettle": true]
    #expect(Actions.saving(next, into: [holder]) == [["id": "holder", "runOnWorktreeCreate": true, "runOnSettle": false], next])
    #expect(Actions.saving(["id": "holder"], into: [holder]) == [["id": "holder"]])
  }

  @Test func aProjectsOwnActionsComeFirst() {
    let shared: JSON = ["id": "shared"]
    let own: JSON = ["id": "own"]
    let settings: JSON = ["defaultProjectScripts": [shared], "projectSettingsOverrides": ["p": ["defaultProjectScripts": [own]]]]
    #expect(Actions.list(in: settings, project: "p", raw: [:]) == [own])
    #expect(Actions.list(in: settings, project: "q", raw: [:]) == [shared])
    #expect(Actions.list(in: settings, project: "q", raw: ["scripts": [own]]) == [own])
  }

  @Test func groupsArchivedThreadsByProjectNewestFirst() {
    let snapshot: JSON = [
      "projects": [["id": "b", "title": "beta", "workspaceRoot": "/b"], ["id": "a", "title": "Alpha", "workspaceRoot": "/a"]],
      "threads": [
        ["id": "1", "title": "Old", "projectId": "b", "archivedAt": "2026-01-01T00:00:00.000Z"],
        ["id": "2", "title": "New", "projectId": "b", "archivedAt": "2026-02-01T00:00:00.000Z"],
        ["id": "3", "title": "Other", "projectId": "a", "archivedAt": "2026-01-01T00:00:00.000Z"],
      ],
    ]
    let threads = Archived.list(snapshot, server: "s", name: "Server")
    let groups = Archived.groups(threads, matching: "")
    #expect(groups.map(\.title) == ["Alpha", "beta"])
    #expect(groups.last?.threads.map(\.title) == ["New", "Old"])
    #expect(Archived.groups(threads, matching: "old").flatMap(\.threads).map(\.id) == ["1"])
    #expect(Archived.groups(threads, matching: "/a").map(\.title) == ["Alpha"])
  }

  @Test func saysWhatACleanupDid() {
    #expect(Space.minutes(liveBytes: 0) == 1)
    #expect(Space.minutes(liveBytes: Double(5 << 30)) == 3)
    #expect(Space.summary(["counts": ["failed": 1], "bytesFreed": 0]) == "0 bytes recovered. 1 item couldn’t be removed.")
    #expect(Space.counts(["counts": ["removed": 2, "kept": 3]]) == "2 removed, 3 kept")
  }

  @Test func onlyARuleThatRemovesSomethingCounts() {
    #expect(!Space.isCleaning([:]))
    #expect(Space.isCleaning(["storageCleanup": ["logsAfterDays": 7]]))
    #expect(Space.isCleaning(["projectSettingsOverrides": ["p": ["worktreeCleanup": ["mode": "custom"]]]]))
    #expect(!Space.isCleaning(["worktreeCleanup": ["mode": "off"], "storageCleanup": ["worktreeOnMerge": true]]))
  }
}

/// The cases of T3's DiagnosticsSettings.logic.test.ts, and what the copied report may hold.
struct ReportTests {
  private let english = Locale(identifier: "en_US")

  @Test func writesDurationsAsT3Does() {
    #expect(Report.duration(1500, locale: Locale(identifier: "de_DE")) == "1,50 s")
    #expect(Report.duration(12340, locale: Locale(identifier: "de_DE")) == "12,3 s")
    #expect(Report.duration(999.4, locale: english) == "999 ms")
    #expect(Report.duration(1999.6, locale: english) == "2 s")
    #expect(Report.duration(10000, locale: english) == "10 s")
  }

  @Test func theReportHoldsNoNamesAddressesPathsOrMessages() {
    let config: JSON = [
      "environment": ["serverVersion": "1.2.3", "label": "SECRET machine", "platform": ["os": "darwin", "arch": "arm64"]],
      "providers": [["driver": "codex", "installed": true, "version": "9", "status": "ready", "message": "SECRET", "auth": ["email": "SECRET"]]],
      "cwd": "/SECRET",
    ]
    let processes: JSON = [
      "processes": [
        ["command": "/SECRET/bin/SECRET-tool --key SECRET", "cpuPercent": 1, "rssBytes": 0],
        ["command": "/opt/bin/node /SECRET/server.js", "cpuPercent": 2, "rssBytes": 0],
      ]
    ]
    let traces: JSON = [
      "recordCount": 5, "traceFilePath": "/SECRET", "latestFailures": [["cause": "SECRET"]], "logLevelCounts": ["WARN": 2],
    ]
    let text = Report.text(facts: [("Threads", "3")], config: config, processes: processes, traces: traces)
    #expect(!text.contains("SECRET"))
    #expect(text.contains("Server version: 1.2.3"))
    #expect(text.contains("codex 9, ready"))
    #expect(text.contains("node, 2.0%"))
    #expect(text.contains("other, 1.0%"))
    #expect(text.contains("Log WARN: 2"))
  }
}
