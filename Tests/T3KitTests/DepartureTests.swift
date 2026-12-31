import Foundation
import Testing

@testable import T3Kit

@Suite struct DepartureTests {
  private func entry(_ item: String, isLocal: Bool = true) throws -> Entry {
    try #require(Entry(JSON.parse(Data(item.utf8)), isLocal: isLocal))
  }

  @Test func aRequestToMoveSaysHowItWasAnswered() throws {
    #expect(try entry(#"{"id":"i","type":"handoff_request","handoffStatus":"pending"}"#).content == .moveRequest)
    #expect(
      try entry(#"{"id":"i","type":"handoff_request","handoffStatus":"pending"}"#, isLocal: false).content
        == .notice("Move this thread · Waiting in the original thread"))
    #expect(
      try entry(#"{"id":"i","type":"handoff_request","handoffStatus":"accepted","acceptedLabel":"Homelab"}"#).content
        == .notice("Move this thread · Accepted for Homelab"))
    #expect(try entry(#"{"id":"i","type":"handoff_request","handoffStatus":"declined"}"#).content == .notice("Move this thread · Declined"))
  }

  @Test func aThreadKnowsItsMove() throws {
    let json = try JSON.parse(Data(#"{"id":"a","projectId":"p","handoff":{"state":"departed","environmentId":"e","label":"Homelab","threadId":"b"}}"#.utf8))
    let thread = try #require(ThreadSummary(json))
    #expect(thread.departure?.threadId == "b")
    #expect(thread.departure?.closesComposer == true)
    #expect(try #require(ThreadSummary(json, archived: true)).moveFacts.isArchived)
  }

  @Test func aProjectKeepsWhereItWasClonedFrom() throws {
    var shell = Shell()
    let known = #"{"id":"p","workspaceRoot":"/w","repositoryIdentity":{"canonicalKey":"k","rootPath":"/w","locator":{"remoteUrl":"https://example.com/a/b"}}}"#
    shell.apply(try JSON.parse(Data(#"{"kind":"snapshot","snapshot":{"snapshotSequence":1,"projects":[\#(known)],"threads":[]}}"#.utf8)))
    shell.apply(try JSON.parse(Data(#"{"kind":"project.updated","sequence":2,"project":{"id":"p","title":"New","workspaceRoot":"/w"}}"#.utf8)))
    #expect(shell.projects.first?.title == "New")
    #expect(shell.projects.first?.remote == "https://example.com/a/b")
    #expect(shell.projects.first?.repositoryRoot == "/w")
  }
}
