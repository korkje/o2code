import Foundation
import T3Kit
import Testing
@testable import PullRequests

private let gitlab = Mentions.Support(mentions: true, sigils: ["#", "!"])

private func detect(_ text: String, _ cursor: Int? = nil, _ support: Mentions.Support = gitlab) -> Mentions.Trigger? {
  Mentions.detect(text as NSString, at: cursor ?? text.utf16.count, support: support)
}

/// The cases of T3's pullRequestComposerTrigger.test.ts.
@Suite struct MentionTests {
  @Test(arguments: [
    ("@", 0, "@", ""),
    ("cc @ju", 3, "@", "ju"),
    ("line one\n@first.last", 9, "@", "first.last"),
    ("see #12", 4, "#", "12"),
    ("after !5", 6, "!", "5"),
    ("#crash", 0, "#", "crash"),
    ("Thanks (@ju)", 8, "@", "ju"),
    ("(cc @ju)", 4, "@", "ju"),
    ("请看，@ju", 3, "@", "ju"),
    ("请看（#12）", 3, "#", "12"),
  ]) func findsTheTrigger(_ text: String, start: Int, sigil: String, query: String) {
    let cursor = start + 1 + query.utf16.count
    #expect(detect(text, cursor) == Mentions.Trigger(sigil: sigil, query: query, range: NSRange(location: start, length: cursor - start)))
  }

  @Test(arguments: [
    ("mail me at jane@example.com", 27), ("@jane done", 10), ("## Heading", 2), ("(jane@example.com)", 17), ("(see #12)", 8),
  ]) func ignores(_ text: String, cursor: Int) {
    #expect(detect(text, cursor) == nil)
  }

  @Test func onlyWhatTheHostCompletes() {
    #expect(detect("@ju", nil, .init()) == nil)
    #expect(detect("!important", nil, .init(mentions: true, sigils: ["#"])) == nil)
    let support = Mentions.Support(capabilities: ["mentions": true, "referenceSigils": ["#", "?"]])
    #expect(support == .init(mentions: true, sigils: ["#"]))
    #expect(Mentions.Support(capabilities: ["comment": true]).isEmpty)
    #expect(Mentions.Support(capabilities: nil).isEmpty)
  }

  @Test(arguments: [
    ("", "thanks @julius ", 15, false),
    // Past a skipped space the caret is off the token, so returning to it reopens the list.
    (" )", "thanks @julius )", 15, false),
    (")", "thanks @julius)", 14, true),
    ("）", "thanks @julius）", 14, true),
  ]) func replacesThePartialToken(_ suffix: String, inserted: String, cursor: Int, stillTriggers: Bool) throws {
    let text = "thanks @ju\(suffix)" as NSString
    let trigger = try #require(Mentions.detect(text, at: 10, support: gitlab))
    let next = Mentions.insert("@julius", into: text, at: trigger)
    #expect(text.replacingCharacters(in: next.range, with: next.text) == inserted)
    #expect(next.cursor == cursor)
    #expect(next.stillTriggers == stillTriggers)
  }

  @Test(arguments: [
    ("#", "#crash", "crash"), ("!", "#12", nil), ("#", "#0042", "42"), ("!", "!0042", "42"), ("#", "#000", "0"), ("@", "@007", "007"),
  ] as [(String, String, String?)]) func sendsTheSettledSearch(_ sigil: String, key: String, sent: String?) {
    #expect(Mentions.search(.init(sigil: sigil, query: "", range: NSRange()), settled: key) == sent)
  }

  @Test func nothingIsSearchedBeforeTypingSettles() {
    #expect(Mentions.search(.init(sigil: "@", query: "ju", range: NSRange()), settled: nil) == nil)
    #expect(Mentions.search(.init(sigil: "@", query: "", range: NSRange()), settled: "@") == nil)
    // A long query is cut at what the server takes, never through a character.
    let long = Mentions.Trigger(sigil: "@", query: String(repeating: "a", count: 99) + "𝕏tail", range: NSRange())
    #expect(Mentions.key(long) == "@" + String(repeating: "a", count: 99))
  }

  @Test func narrowsPeopleByLoginOrName() {
    let users: [JSON] = [["login": "TonybynMp4", "name": .null], ["login": "16g", "name": "Tom"], ["login": "theo", "name": "Theo"]]
    #expect(Mentions.people(users, typed: "to", limit: 5).map { $0["login"]?.string } == ["TonybynMp4", "16g"])
    #expect(Mentions.people(users, typed: "", limit: 2).count == 2)
    #expect(Mentions.people([["login": "rene", "name": "René Łukasz"]], typed: "rene lu", limit: 5).count == 1)
  }

  private func narrowed(_ candidates: [(String, Int, String)], _ sigil: String, _ query: String) -> [String] {
    let list: [JSON] = candidates.map { ["reference": JSON($0.0), "number": .number(Double($0.1)), "title": JSON($0.2)] }
    return Mentions.references(list, sigil: sigil, query: query, limit: 5).compactMap { $0["reference"]?.string }
  }

  @Test func keepsTheSigilsKindByNumberOrTitle() {
    let list = [("#12", 12, "Crash on start"), ("!12", 12, "Fix the crash"), ("#3", 3, "Issue 12 follow-up"), ("#120", 120, "Docs")]
    #expect(narrowed(list, "#", "12") == ["#12", "#3", "#120"])
    #expect(narrowed(list, "!", "CRASH") == ["!12"])
    #expect(narrowed(list, "#", "") == ["#12", "#3", "#120"])
  }

  @Test func matchesPaddedNumbersByNumber() {
    let list = [("#42", 42, "Fix crash"), ("!42", 42, "Merge fix"), ("#420", 420, "Unrelated"), ("#9", 9, "Ref 0042"), ("#10", 10, "Ref 42")]
    #expect(narrowed(list, "#", "0042") == ["#42", "#420", "#9"])
    #expect(narrowed(list, "!", "0042") == ["!42"])
    #expect(narrowed(list, "#", "0") == ["#9"])
    #expect(narrowed(list, "#", "000") == [])
  }

  @Test func suggestsAtMostEight() {
    let options: JSON = ["authors": .array((1...12).map { ["login": JSON("user\($0)"), "name": JSON($0 == 1 ? "user1" : "Person \($0)")] })]
    let found = Mentions.suggestions(.init(sigil: "@", query: "user", range: NSRange()), from: options)
    #expect(found.count == 8)
    #expect(found.first?.token == "@user1" && found.first?.detail == "")
    #expect(found[1].detail == "Person 2")
  }
}
