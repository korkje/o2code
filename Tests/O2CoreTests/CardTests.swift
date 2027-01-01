import T3Kit
import Testing

@testable import O2Core

@MainActor struct CardTests {
  private func places(_ parts: [(CardStack.Part, Double)]) -> [Double?] {
    CardStack.places(parts.map { (part: $0.0, height: $0.1) }).places.map { $0?.y }
  }

  @Test func drawsLinesOnlyBetweenRowsThatShow() {
    #expect(places([(.row, 20), (.line, 1), (.row, 20)]) == [0, 26, 33])
    // An empty section leaves one line, not two, and none at either end.
    #expect(places([(.line, 1), (.row, 20), (.line, 1), (.row, 0), (.line, 1), (.row, 20), (.line, 1)]) == [nil, 0, nil, nil, 26, 33, nil])
    #expect(places([(.row, 20), (.row, 20)]) == [0, 22])
  }

  @Test func saysWhenNothingIsChosen() {
    #expect(places([(.row, 0), (.line, 1), (.whenEmpty, 30)]) == [nil, nil, 0])
    #expect(places([(.row, 20), (.whenEmpty, 30)]) == [0, nil])
  }

  @Test func startsWithWhatT3Shows() {
    let choices = Choices(own: [:], t3: [:])
    #expect(CardItem.allCases.filter { !choices.shows($0) } == [.gitActions, .usage])
    #expect(choices.hasDefaultCard)
    choices.show(.usage, true)
    #expect(choices.shows(.usage) && !choices.hasDefaultCard)
    choices.resetCard()
    #expect(choices.hasDefaultCard)
  }

  @Test func rowsSplitFromAnotherFollowItUntilChosen() {
    let choices = Choices(own: [:], t3: ["threadDetailsItems": ["environment": false], "threadDetailsUsageEnabled": true])
    #expect(!choices.shows(.workspace) && choices.shows(.usage))
    choices.show(.environment, true)
    #expect(choices.shows(.environment) && !choices.shows(.workspace))
  }

  @Test func picksTheEditorUsedLast() {
    #expect(Editors.preferred(among: ["zed", "vscode"], last: nil) == "vscode")
    #expect(Editors.preferred(among: ["zed", "vscode"], last: "zed") == "zed")
    #expect(Editors.preferred(among: ["zed"], last: "cursor") == "zed")
    #expect(Editors.preferred(among: [], last: "zed") == nil)
  }
}
