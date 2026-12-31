import Testing

@testable import O2Core

@MainActor struct ThreadMapTests {
  @Test func findsTheMessageAtAHeight() {
    #expect(ThreadMap.index(at: 0, of: 90, count: 10) == 0)
    #expect(ThreadMap.index(at: 44, of: 90, count: 10) == 4)
    // The pointer can be just outside at both ends.
    #expect(ThreadMap.index(at: 91, of: 90, count: 10) == 9 && ThreadMap.index(at: -2, of: 90, count: 10) == 0)
    #expect(ThreadMap.index(at: 5, of: 90, count: 0) == nil)
  }

  @Test func saysAMessageInOneLine() {
    #expect(ThreadMap.plain("## What *changed*\n\n- `one`\n- two\n\nSee [the docs](https://example.com).") == "What changed one two See the docs.")
  }

  @Test func stepsBetweenMessagesAndStopsAtTheEnds() {
    let map = ThreadMap()
    var went: [String] = []
    map.go = { id in
      went.append(id)
      map.reach(map.stops.firstIndex { $0.id == id })
    }
    map.show(["a", "b", "c"].map { .init(id: $0, question: $0) })
    map.reach(2)
    for step in [1, -1, -1, -1, 1] { map.step(step) }
    #expect(went == ["b", "a", "b"])
  }
}
