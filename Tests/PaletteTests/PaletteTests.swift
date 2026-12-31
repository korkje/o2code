import T3Kit
import Testing
@testable import Palette

@Suite struct RankingTests {
  func order(_ query: String, _ titles: [String]) -> [String] {
    let ranking = Ranking(query)
    return titles.compactMap { title in ranking.score(title).map { (title, $0) } }.sorted { $0.1 > $1.1 }.map(\.0)
  }

  @Test func putsTheClosestFirst() {
    #expect(order("set", ["Reset layout", "Settings", "Open settings", "Set"]) == ["Set", "Settings", "Open settings", "Reset layout"])
  }

  @Test func needsEveryWordInAnyOrder() {
    #expect(order("test flaky", ["Fix the flaky checkout test", "Flaky network", "Test plan"]) == ["Fix the flaky checkout test"])
  }

  @Test func ignoresCaseAndAccents() { #expect(order("creme", ["Crème brûlée"]) == ["Crème brûlée"]) }

  @Test func findsALaterWordStart() throws {
    let ranking = Ranking("run")
    #expect(try #require(ranking.score("Prune and run")) > #require(ranking.score("Prune andirun")))
  }

  @Test func countsOtherTextForLess() throws {
    let ranking = Ranking("harbor")
    #expect(try #require(ranking.score("Harbor")) > #require(ranking.score("Sync edits", more: ["harbor"])))
    #expect(ranking.score("Sync edits", more: ["fieldnotes"]) == nil)
  }
}

@Suite struct AnswerTests {
  @Test func readsMatchesFromOldAndNewServers() {
    let found = Palette.read(["matches": [["threadId": "a", "snippet": "x", "quality": .number(1.25)], ["threadId": "b"], ["snippet": "lost"]]], server: "s")
    #expect(found.map { $0.thread.id } == ["a", "b"] && found.map { $0.quality } == [1.25, 0])
    #expect(Palette.read(nil, server: "s").isEmpty)
  }
}
