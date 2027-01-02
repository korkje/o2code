import Foundation
import Testing

@testable import T3Kit

@Suite struct MarkTests {
  private func entry(_ item: JSON, isLocal: Bool = true) throws -> Entry {
    try #require(Entry(.object(["id": "e", "runId": "r1", "ordinal": 0, "status": "completed"].merging(item.object ?? [:]) { $1 }), isLocal: isLocal))
  }

  @Test func saysHowAMessageCameIn() throws {
    #expect(try entry(["type": "user_message", "text": "a", "inputIntent": "steer"]).delivery == .steered)
    #expect(try entry(["type": "user_message", "text": "a", "inputIntent": "steer", "status": "pending"]).delivery == .unread)
    #expect(try entry(["type": "user_message", "text": "a", "inputIntent": "promoted_queued_to_steer", "status": "cancelled"]).delivery == .cancelled)
    #expect(try entry(["type": "user_message", "text": "a", "inputIntent": "turn_start", "status": "failed"]).delivery == .failed)
    #expect(try entry(["type": "user_message", "text": "a", "inputIntent": "turn_start"]).delivery == nil)
  }

  @Test func tellsWhereAThreadCameFrom() throws {
    #expect(try entry(["type": "fork", "source": ["type": "run", "threadId": "t0"]]).mark == .fork(source: Related(threadId: "t0")))
    #expect(try entry(["type": "fork", "source": ["type": "provider"]]).mark == .fork(source: nil))
    #expect(try entry(["type": "thread_created", "targetThreadId": "t2", "title": "New"]).mark == .created(Related(threadId: "t2", title: "New")))
    let handoff = try entry(["type": "handoff", "fromProviderInstanceIds": ["codex"], "toProviderInstanceId": "claudeAgent", "toModel": "opus"])
    #expect(handoff.mark == .handoff(from: [.init(agentId: "codex")], to: .init(agentId: "claudeAgent", model: "opus")))
  }

  @Test func namesWhoAskedForAStop() throws {
    let asked = try entry(["type": "run_interrupt_request", "message": "", "stoppedBy": ["threadId": "t9", "title": "Lead"], "unresponsiveAt": "2027-01-01T10:00:00.000Z"])
    #expect(asked.stopRequest?.by == Related(threadId: "t9", title: "Lead") && asked.stopRequest?.unresponsiveSince != nil)
    #expect(try entry(["type": "run_interrupt_result", "message": "You stopped it"]).mark == .stopped(reason: "You stopped it"))
  }

  @Test func asksOnlyWhereTheRequestWasMade() throws {
    #expect(try entry(["type": "link_request", "linkStatus": "pending"]).content == .linkRequest)
    #expect(try entry(["type": "link_request", "linkStatus": "pending"], isLocal: false).content == .notice("Link a machine · Waiting in the original thread"))
    #expect(try entry(["type": "link_request", "linkStatus": "linked", "linkedLabel": "Attic"]).content == .notice("Linked Attic"))
    #expect(try entry(["type": "feedback_request", "feedbackStatus": "declined"]).content == .notice("Report to the T3 team · Not sent"))
  }

  @Test func knowsAGuestAndAMove() throws {
    let named = try entry(["type": "user_message", "text": "a", "context": ["version": 1, "records": [
      ["contextId": "c1", "kind": "image", "attachmentId": "a1"], ["contextId": "c2", "kind": "thread", "threadId": "t1"],
      ["contextId": "c3", "kind": "review-comment", "filePath": "a.swift"], ["contextId": "c4", "kind": "skill", "name": "x"],
      ["contextId": "c5", "kind": "review-comment", "filePath": "a.swift", "pullRequest": ["url": "https://example.com/pull/1"]],
    ]]])
    #expect(named.references == ["c1": .attachment("a1"), "c2": .thread("t1"), "c3": .file("a.swift"), "c5": .page("https://example.com/pull/1")])
    let guest = try entry(["type": "user_message", "text": "wrapped", "createdBy": "agent", "context": ["guest": ["name": "Robin", "text": "Hi"]]])
    #expect(guest.guest == "Robin" && guest.sender == nil && guest.content == .user("Hi", attachments: []))
    let moved = try entry(["type": "user_message", "text": "", "messageId": "thread:import:0af1:continue", "linkedSender": ["threadId": "t1", "title": "Before"]])
    #expect(moved.movedFrom?.title == "Before")
  }
}
