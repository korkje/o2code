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
  }

  /// "2026-06-0<day>".
  private func at(_ day: Int) -> JSON { .string("2026-06-0\(day)T09:00:00Z") }

  @Test func aGroupHasThePlaceOfItsFirstThread() throws {
    let now = Date(timeIntervalSince1970: 1_781_100_000)
    let threads = [
      try thread("a1", "a", ["createdAt": at(1)]), try thread("a2", "a", ["createdAt": at(5), "latestRunRequestedAt": at(7)]),
      try thread("b1", "b", ["createdAt": at(3)]), try thread("b2", "b", ["createdAt": at(4)]),
    ]
    // The latest run was in a2, but its group is the older one. New threads come below the others.
    #expect(names(ThreadShelves(threads, now: now).parts(of: .active)) == ["b(b1 b2)", "a(a1 a2)"])
    // A first thread that is settled still holds the place.
    let settled = [try thread("b1", "b", ["createdAt": at(3), "settledOverride": "settled"])] + threads.filter { $0.id != "b1" }
    #expect(names(ThreadShelves(settled, now: now).parts(of: .active)) == ["b(b2)", "a(a1 a2)"])
  }

  /// T3's own test of the same.
  @Test func movesInsideAGroupStayWhenItsFirstThreadSettles() throws {
    func rows(_ more: [String: JSON] = [:]) throws -> [ThreadSummary] {
      let a = try thread("a", "g", ["createdAt": at(1)].merging(more) { $1 })
      let place = ThreadSummary.orderKey(a.createdAt)
      let b = OrderKey.between(nil, place)!, d = OrderKey.between(b, place)!
      return [
        a, try thread("b", "g", ["createdAt": at(2), "activeOrderKey": .string(b), "activeOrderAt": at(8)]), try thread("c", "g", ["createdAt": at(3)]),
        try thread("d", "g", ["createdAt": at(4), "activeOrderKey": .string(d), "activeOrderAt": at(8)]),
      ]
    }
    #expect(ThreadShelves(try rows(), now: .now, separatesWorking: false).active.map(\.id) == ["b", "d", "a", "c"])
    #expect(ThreadShelves(try rows(["settledOverride": "settled"]), now: .now, separatesWorking: false).active.map(\.id) == ["b", "d", "c"])
  }

  /// The threads as they come back from the server after a move.
  private func after(_ move: ThreadMove, _ fields: [String: [String: JSON]], groups: [String: String], now: Date) throws -> [ThreadSummary] {
    var fields = fields
    for step in move.steps {
      let command = step.command.request().payload
      let id = try #require(command["threadId"]?.string)
      if command["type"]?.string == "thread.active.reorder" {
        fields[id]!["activeOrderKey"] = command["orderKey"]
        fields[id]!["activeOrderAt"] = .date(now)
      } else {
        fields[id]!["pinOrderKey"] = command["orderKey"]
        if command["type"]?.string == "thread.pin" { fields[id]!["pinnedAt"] = .date(now) }
      }
    }
    return try fields.map { try thread($0, groups[$0], $1) }
  }

  @Test(arguments: [true, false]) func movesAWholeGroupAmongTheActiveOnes(separatesWorking: Bool) throws {
    let now = Date(timeIntervalSince1970: 1_781_100_000)
    let fields: [String: [String: JSON]] = [
      "a1": ["createdAt": at(1)], "a2": ["createdAt": at(2)], "b1": ["createdAt": at(3)], "c1": ["createdAt": at(4)], "c2": ["createdAt": at(5)],
      "loose": ["createdAt": at(6)],
    ]
    let groups = ["a1": "a", "a2": "a", "b1": "b", "c1": "c", "c2": "c"]
    let shelves = ThreadShelves(try fields.map { try thread($0, groups[$0], $1) }, now: now, separatesWorking: separatesWorking)
    #expect(names(shelves.parts(of: .active)) == ["c(c1 c2)", "b(b1)", "a(a1 a2)", "loose"])
    func move(_ group: String, _ index: Int) -> ThreadMove? {
      ThreadMove(group: group, on: .active, at: index, shown: shelves, all: shelves, now: now) { _ in true }
    }
    #expect(move("c", 0) == nil && move("c", 1) == nil && move("a", 9) == nil && move("gone", 0) == nil)
    for (group, index, expected) in [
      ("a", 0, ["a(a1 a2)", "c(c1 c2)", "b(b1)", "loose"]), ("a", 1, ["c(c1 c2)", "a(a1 a2)", "b(b1)", "loose"]),
      ("c", 2, ["b(b1)", "c(c1 c2)", "a(a1 a2)", "loose"]), ("c", 9, ["b(b1)", "a(a1 a2)", "c(c1 c2)", "loose"]),
    ] {
      let next = try #require(move(group, index))
      #expect(names(next.applied(to: shelves).parts(of: .active)) == expected)
      #expect(!next.isDone(in: shelves))
      let later = ThreadShelves(try after(next, fields, groups: groups, now: now), now: now, separatesWorking: separatesWorking)
      #expect(names(later.parts(of: .active)) == expected)
      #expect(next.isDone(in: later))
    }
    #expect(ThreadMove(group: "a", on: .active, at: 0, shown: shelves, all: shelves, now: now) { _ in false } == nil)
  }

  @Test func movesGroupsAndThreadsAmongThePinnedOnes() throws {
    let now = Date(timeIntervalSince1970: 1_781_100_000)
    func pin(_ key: String, _ day: Int) -> [String: JSON] { ["createdAt": at(day), "pinnedAt": at(8), "pinOrderKey": .string(key)] }
    // a2 is not pinned itself, and is there because of a1.
    let fields: [String: [String: JSON]] = ["x": pin("f", 1), "a1": pin("j", 2), "a2": ["createdAt": at(3)], "y": pin("n", 4), "b1": pin("r", 5), "new": ["createdAt": at(6)]]
    let groups = ["a1": "a", "a2": "a", "b1": "b"]
    let threads = try fields.map { try thread($0, groups[$0], $1) }
    let shelves = ThreadShelves(threads, now: now)
    #expect(names(shelves.parts(of: .pinned)) == ["x", "a(a1 a2)", "y", "b(b1)"])

    let down = try #require(ThreadMove(group: "a", on: .pinned, at: 3, shown: shelves, all: shelves, now: now) { _ in true })
    #expect(down.steps.count == 1)
    #expect(names(down.applied(to: shelves).parts(of: .pinned)) == ["x", "y", "a(a1 a2)", "b(b1)"])
    let later = ThreadShelves(try after(down, fields, groups: groups, now: now), now: now)
    #expect(names(later.parts(of: .pinned)) == ["x", "y", "a(a1 a2)", "b(b1)"] && down.isDone(in: later))

    // A thread can land between two groups.
    let new = try #require(threads.first { $0.id == "new" })
    let pinned = try #require(ThreadMove(new, to: .pinned, at: 2, shown: shelves, all: shelves, now: now) { _ in true })
    #expect(names(ThreadShelves(try after(pinned, fields, groups: groups, now: now), now: now).parts(of: .pinned)) == ["x", "a(a1 a2)", "new", "y", "b(b1)"])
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
