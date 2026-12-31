import T3Kit
import Testing

@testable import O2Core

@MainActor struct ChoicesTests {
  @Test func startsFromT3AndKeepsWhatIsChosenHere() {
    var kept: JSON = .null
    let choices = Choices(own: ["chatWidth": "wide"], t3: ["chatWidth": "full", "sendShortcut": "mod-enter", "confirmThreadArchive": true]) { kept = $0 }
    #expect(choices.chatWidth == .wide)
    #expect(choices.sendKey == .command)
    #expect(choices.asksBeforeArchiving && choices.asksBeforeDeleting && !choices.asksBeforeUnpinning)
    choices.sendKey = .enter
    #expect(choices.sendKey == .enter)
    // Only what was chosen here is kept, so the rest goes on following T3.
    #expect(kept == ["chatWidth": "wide", "sendShortcut": "enter"])
  }

  @Test func readsPastValuesFromANewerT3() {
    let choices = Choices(own: [:], t3: ["chatWidth": "enormous", "sidebarProjectSortOrder": "manual", "toolCallVisibility": 3])
    #expect(choices.chatWidth == .comfortable && choices.projectOrder == .recent && choices.toolCalls == .all)
  }

  @Test func knowsWhenReturnSends() {
    let choices = Choices(own: [:], t3: [:])
    #expect(!choices.sendNeedsCommand("a\nb"))
    choices.sendKey = .commandForSeveralLines
    #expect(choices.sendNeedsCommand("a\nb") && !choices.sendNeedsCommand("a"))
    choices.sendKey = .command
    #expect(choices.sendNeedsCommand(""))
  }

  @Test func keepsTheTextReadable() {
    let choices = Choices(own: ["textSize": 400], t3: [:])
    #expect(choices.textSize == 20)
    choices.textSize = 2
    #expect(choices.textSize == 11)
  }
}
