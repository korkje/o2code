import Foundation
import Testing

@testable import T3Kit

struct ThreadGroupTests {
  private func thread(_ id: String, _ group: String? = nil, _ more: [String: JSON] = [:]) throws -> ThreadSummary {
    var fields: [String: JSON] = ["id": .string(id), "projectId": "p", "status": "idle", "createdAt": "2026-01-01T00:00:00Z"]
    if let group { fields["group"] = ["id": .string(group), "name": .string("Group \(group)")] }
    return try #require(ThreadSummary(.object(fields.merging(more) { $1 })))
  }

  private func names(_ parts: [ShelfPart]) -> [String] {
    parts.map { part in
      switch part {
      case .thread(let thread): thread.id
      case .group(let group, let members): "\(group.id)(\(members.map(\.id).joined(separator: " ")))"
      }
    }
  }

  @Test func keepsAGroupTogether() throws {
    let threads = [try thread("1"), try thread("2", "a"), try thread("3", "b"), try thread("4"), try thread("5", "a")]
    #expect(names(ShelfPart.parts(threads, groupsFirst: false)) == ["1", "a(2 5)", "b(3)", "4"])
    #expect(names(ShelfPart.parts(threads, groupsFirst: true)) == ["a(2 5)", "b(3)", "1", "4"])
  }

  @Test func aGroupStaysInPlaceWhileItsThreadsRunOrOneIsPinned() throws {
    let busy: [String: JSON] = ["status": "running", "latestRunId": "r"]
    let shelves = ThreadShelves([try thread("1", nil, busy), try thread("2", "a", busy)], now: .now)
    #expect(shelves.working.map(\.id) == ["1"] && shelves.active.map(\.id) == ["2"])
    let pinned = ThreadShelves([try thread("1", "a", ["pinnedAt": "2026-01-01T00:00:00Z"]), try thread("2", "a"), try thread("3")], now: .now)
    #expect(pinned.pinned.map(\.id) == ["1", "2"] && pinned.active.map(\.id) == ["3"])
    #expect(pinned.ungrouped.pinned.isEmpty && pinned.ungrouped.active.map(\.id) == ["3"])
  }

  @Test func offersGroupsThatAreNotOver() throws {
    let threads = [
      try thread("1", "b"), try thread("2", "a", ["settledOverride": "settled"]), try thread("3", "a"),
      try thread("4", "c", ["settledOverride": "settled"]),
    ]
    #expect(ThreadGroup.open(in: threads).map(\.id) == ["a", "b"])
  }

  @Test func acceptsOnlyNamesThatT3Does() throws {
    #expect(ThreadGroup(named: " \n ") == nil)
    #expect(ThreadGroup(named: " Spring\tlaunch \n")?.name == "Spring launch")
    #expect(try #require(ThreadGroup(named: String(repeating: "🚀", count: 60))).name.utf16.count == 80)
    // An icon of a kind this version doesn't know goes back as it came.
    let group = try #require(ThreadGroup(["id": "g", "name": "G", "icon": ["kind": "hologram"]]))
    #expect(group.icon == nil && group.renamed("H")?.json == ["id": "g", "name": "H", "icon": ["kind": "hologram"]])
  }
}

@Suite struct GroupEditingTests {
  @Test func anIconStaysAsItCameUnlessItIsChanged() throws {
    let json = try JSON.parse(Data(#"{"id":"g","name":"Old","icon":{"kind":"lucide","name":"rocket","color":"red","later":1}}"#.utf8))
    let group = try #require(ThreadGroup(json))
    #expect(group.edited(name: "New", icon: group.icon)?.json["icon"]?["later"]?.int == 1)
    #expect(group.edited(name: "New", icon: nil)?.json["icon"] == nil)
    #expect(group.edited(name: "New", icon: .emoji("🚀"))?.json["icon"]?["emoji"]?.string == "🚀")
    #expect(group.edited(name: " ", icon: nil) == nil)
  }

  @Test func aNewThreadCanStartInAGroup() throws {
    let group = try #require(ThreadGroup(named: "Launch"))
    func launch(_ group: ThreadGroup?) -> JSON {
      Command.launch(projectId: "p", text: "Hi", model: ModelChoice(agentId: "a", model: "m"), mode: .askFirst, isPlanning: false, inNewWorktree: false, group: group).payload
    }
    #expect(launch(group)["group"]?["name"]?.string == "Launch")
    #expect(launch(nil)["group"] == nil)
  }
}
