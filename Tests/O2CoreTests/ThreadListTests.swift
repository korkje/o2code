import Foundation
import Testing

@testable import O2Core
@testable import T3Kit

@MainActor struct ThreadListTests {
  private func thread(_ id: String, _ title: String, _ more: [String: JSON] = [:]) throws -> ThreadSummary {
    let base: [String: JSON] = ["id": .string(id), "title": .string(title), "projectId": "p", "createdAt": "2026-12-01T10:00:00.000Z", "updatedAt": "2026-12-01T10:00:00.000Z"]
    var thread = try #require(ThreadSummary(.object(base.merging(more) { $1 })))
    thread.serverId = "s"
    return thread
  }

  @Test func previewsADraftInOneLine() {
    #expect(UnsentDraft.preview("\n  Look at [the plan](file:///x) again\nand more", attachments: 0) == "Look at the plan again")
    #expect(UnsentDraft.preview(" ", attachments: 1) == "1 attachment")
    #expect(UnsentDraft.preview("", attachments: 3) == "3 attachments")
  }

  @Test func keepsDraftsWithTheirPlace() {
    let project = Ref(server: "s", id: "p")
    let begun = UnsentDraft(at: .newThread(project, draft: "d1"), id: "new d1", text: "One", attachments: 0, createdAt: Date(timeIntervalSince1970: 1))
    let reply = UnsentDraft(at: .thread(Ref(server: "s", id: "t")), id: "t s", text: "Two", attachments: 0, createdAt: Date(timeIntervalSince1970: 2))
    let read = UnsentDraft.read(UnsentDraft.data([begun, reply]))
    #expect(read == [reply, begun])
    #expect(read.map(\.isNewThread) == [false, true])
    #expect(read.map(\.place) == [.thread(Ref(server: "s", id: "t")), .newThread(project, draft: "d1")])
    #expect(read[1].projectRef == project)
    #expect(UnsentDraft.read(Data("nonsense".utf8)).isEmpty)
  }

  @Test func listsTitlesBeforeMessages() throws {
    let threads = try [thread("a", "Nothing here"), thread("b", "Fix the sync"), thread("c", "Sync queue"), thread("d", "Other", ["branch": "sync-x"])]
    let hits = [("a", "the sync"), ("b", "sync again"), ("gone", "sync")].map { ThreadSearch.Hit(thread: Ref(server: "s", id: $0.0), snippet: $0.1, quality: 1) }
    let found = ThreadResult.list(" sync ", in: threads, hits: hits) { _ in nil }
    #expect(found.map(\.thread.id) == ["c", "b", "d", "a"])
    #expect(found.map(\.snippet) == [nil, nil, nil, "the sync"])
  }

  @Test func readsSearchHits() {
    let hits = ThreadSearch.read(["matches": [["threadId": "t", "snippet": "a\n  b", "quality": 2], ["snippet": "no thread"]]], server: "s")
    #expect(hits.map(\.snippet) == ["a b"] && hits.first?.thread == Ref(server: "s", id: "t"))
  }

  @Test func warnsOnlyOfSeverePressure() {
    let pressure = HostPressure(["memory": "severe", "cpu": "elevated", "disk": "severe", "severeSince": ["memory": 1000], "diskFreeBytes": 2_000_000_000])
    #expect(pressure.kinds == [.memory, .disk])
    #expect(pressure.episode(of: .memory) == "1000" && pressure.episode(of: .disk) == "")
    #expect(pressure.explanation(.disk).contains("left"))
  }

  @Test func tellsWhenASnoozedThreadIsBack() throws {
    let snoozed: [String: JSON] = ["snoozedAt": "2026-12-01T10:00:00.000Z", "snoozedUntil": "2026-12-02T10:00:00.000Z"]
    let until = try #require(ISO8601DateFormatter().date(from: "2026-12-02T10:00:00Z"))
    let one = try thread("a", "A", snoozed)
    #expect(!one.hasWoken(at: until.addingTimeInterval(-60)))
    #expect(one.hasWoken(at: until.addingTimeInterval(60)))
    #expect(try !thread("b", "B").hasWoken(at: until))
  }
}
