import Testing
@testable import PullRequests

@Suite struct PagingTests {
  @Test func refreshAfterLoadingMoreStartsFromTheLatestRows() {
    let first = PageLoad(filters: Filters(), connections: [:], generation: 0, page: 0)
    let more = PageLoad(filters: Filters(), connections: [:], generation: 0, page: 1)
    let refresh = PageLoad(filters: Filters(), connections: [:], generation: 1, page: 1)
    #expect(!first.continues(nil))
    #expect(more.continues(first))
    #expect(!refresh.continues(more))
    #expect(!refresh.continues(first))
    #expect(!more.continues(more))
  }

  @Test func cursorBelongsToTheSameFiltersAndConnections() {
    let first = PageLoad(filters: Filters(), connections: [:], generation: 0, page: 0)
    let filtered = PageLoad(filters: Filters(state: "merged"), connections: [:], generation: 0, page: 1)
    let connected = PageLoad(filters: Filters(), connections: ["machine": ObjectIdentifier(PageLoad.self)], generation: 0, page: 1)
    #expect(!filtered.continues(first))
    #expect(!connected.continues(first))
  }
}

extension PagingTests {
  @Test func sharedURLUsesFirstMachineAndItsLatestReading() throws {
    typealias Row = PullRequests.Entry
    func row(_ machine: String, _ role: String, _ time: String) throws -> Row {
      try #require(Row(["projectId": "p", "host": "host.invalid", "repository": "org/repo", "number": 3,
                        "url": "shared", "updatedAt": .string(time)], server: machine, viewers: nil, role: role))
    }
    let early = try row("a", "all", "2025-01-01T00:00:00Z")
    let late = try row("a", "reviewing", "2025-01-02T00:00:00Z")
    let other = try row("b", "authored", "2025-01-03T00:00:00Z")
    for rows in [[other, early, late], [late, early, other]] {
      let merged = Row.merged(rows, machines: ["a", "b"])
      #expect(merged.map(\.id.server) == ["a"])
      #expect(merged.first?.group == "Review requested")
    }
  }
}
