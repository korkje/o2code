import Testing

@testable import Voice

/// T3's cases for what is read aloud (shared/src/readAloud.test.ts).
@Suite struct SpokenTests {
  @Test func readsProseAndIdentifiersWithoutTargetsOrCode() {
    let text = "# Findings\n\nUse **readAloud** and `message.id`. [Details](https://example.com/private).\n\n```ts\nsecret();\n```\n\nDone."
    #expect(Spoken.text(text) == "Findings.\nUse readAloud and message.id. Details.\nDone.")
    #expect(Spoken.text(text, skipsCode: false).contains("secret();"))
    #expect(Spoken.text("![image](https://example.com/image)\n\n<!-- hidden -->") == "")
    #expect(Spoken.text("Hello  \nworld.\n\n> First.\n>\n> Second.") == "Hello.\nworld.\nFirst.\nSecond.")
    #expect(Spoken.text("> [!NOTE]\n> Check the logs.\n\n> [!TIP] Keep this.") == "Check the logs.\n[!TIP] Keep this.")
    #expect(Spoken.text("> \\[!NOTE\\]\n> Check the logs.") == "[!NOTE].\nCheck the logs.")
  }

  @Test func readsOnlyTheFootnotesTheAnswerRefersTo() {
    #expect(Spoken.text("Ship on Friday.\n\n[^old]: Ship on Monday.\n\nNotify the team.") == "Ship on Friday.\nNotify the team.")
    let markdown = [
      "Ship on Friday[^date].", "[^old]: Old plan[^unused].", "[^unused]: Monday.", "[^DATE]: Confirmed[^time].",
      "[^date]: Superseded.", "    [^time]: Noon[^date].",
    ].joined(separator: "\n\n")
    #expect(Spoken.text(markdown, skipsCode: false) == "Ship on Friday.\nConfirmed.\nNoon.")
  }

  @Test func neverReadsDiagramSource() {
    #expect(Spoken.text("Flow:\n\n```mermaid\ngraph TD\n  A-->B\n```\n\nDone.", skipsCode: false) == "Flow:\nDone.")
  }

  @Test func readsFilesAsTheyShow() {
    #expect(
      Spoken.text("Open `apps/server/src/SpeechAligner.ts:120`, [`a.ts:4`](/repo/a.ts#L4), `b.ts:10-20`, and [the reader](src/reader.ts).")
        == "Open SpeechAligner.ts line 120, a.ts line 4, b.ts lines 10 to 20, and the reader.")
  }

  @Test func saysBareAddressesAsAPersonWould() {
    let links = [
      "https://github.com/pingdotgg/t3code/pull/35910",
      "https://github.com/pingdotgg/t3code/commit/7ff4ccb5231f9e0a8d6c4b2e1f0a9b8c7d6e5f4a",
      "https://github.com/pingdotgg/t3code/blob/main/apps/web/src/index.css#L4",
      "https://github.com/o/docs/blob/main/Release%20Notes.md", "https://gitlab.com/o/r/-/blob/main/a%0Ab.md",
      "https://gitlab.com/group/sub/proj/-/merge_requests/7", "<https://t3.codes/docs>", "https://example.org/caf%C3%A9%20menu",
      "https://example.com/api/v2/users?filter=active", "[labeled](https://example.com/a/b/c)", "<http://[::1]:5173/settings>",
      "<https://example.com:/api/v2?token=secret>",
    ].joined(separator: ", ")
    #expect(
      Spoken.text(links)
        == "t3code pull request 35910, t3code commit 7ff4ccb, index.css in t3code, Release Notes.md in docs, a b.md in r, proj merge request 7, t3.codes/docs, example.org/café menu, example.com, labeled, [::1]/settings, example.com."
    )
  }

  @Test func readsCodexDirectivesAsTheyShow() {
    let text = #"See :codex-file-citation{path="/repo/src/app.ts" line_range_start=12}, then :codex-followup[run the tests]{prompt="Run the tests"}."#
    #expect(Spoken.text(text) == "See app.ts line 12, then run the tests.")
    #expect(Spoken.text(#"See :codex-file-citation{path="/repo/src/app.ts"}."#) == "See app.ts.")
  }

  @Test func leavesInlineCodeThatEndsInAColon() {
    #expect(Spoken.text("Add the `label:` key.") == "Add the label: key.")
    #expect(Spoken.text("Use **readAloud**.\nNext  line") == "Use readAloud.\nNext line.")
  }

  @Test func readsShortcutSymbolsAsKeyNames() {
    #expect(Spoken.text("Press ⌘K or `⌥⇧↓`, then ⎋. A → B.") == "Press Command K or Option Shift Down, then Escape. A → B.")
  }

  @Test func endsEveryHeadingItemAndRowAsItsOwnSentence() {
    let text = [
      "## Next steps", "1. Run the tests\n2. Push the branch:\n   - check CI", "| File | Change |\n| --- | --- |\n| a.ts | Adds `x` |",
      "See (the docs)",
    ].joined(separator: "\n\n")
    #expect(Spoken.text(text) == "Next steps.\nRun the tests.\nPush the branch:\ncheck CI.\nFile, Change.\na.ts, Adds x.\nSee (the docs).")
    #expect(Spoken.text("- هل فشل الاختبار؟\n- ٹیسٹ ناکام ہوا۔") == "هل فشل الاختبار؟\nٹیسٹ ناکام ہوا۔")
    #expect(Spoken.text("- 「成功！」\n- 『完了。』」\n- （测试通过。）") == "「成功！」\n『完了。』」\n（测试通过。）")
  }

  @Test func readsOnlyCellsWithinTheHeaderColumns() {
    let table = ["| Type | Meaning |", "| --- | --- |", "| `string | null` | nullable value |", "| a | b | extra |", "| only |", "| text | value |"]
    #expect(Spoken.text(table.joined(separator: "\n")) == "Type, Meaning.\n`string, null`.\na, b.\nonly.\ntext, value.")
  }

  @Test func keepsASpaceTheAnswerHasBeforeAMark() {
    #expect(Spoken.text("Tout est prêt&nbsp;?") == "Tout est prêt ?")
    #expect(Spoken.text("Go to https://example.com, now") == "Go to example.com, now.")
    #expect(Spoken.text("| a | ? |\n| - | - |\n| b | c |") == "a, ?\nb, c.")
  }

  @Test func breaksAndFullPaths() {
    #expect(Spoken.text("| Step | Result |\n| - | - |\n| Run tests | Fix lint<br>Done |") == "Step, Result.\nRun tests, Fix lint.\nDone.")
    #expect(
      Spoken.text("See /Users/me/repo/app.ts:42, then /tmp/x/b.ts:4-9 and /api/users.json.")
        == "See app.ts line 42, then b.ts lines 4 to 9 and /api/users.json.")
  }

  @Test func splitsSentences() {
    #expect(Spoken.sentences("One. Two? Three!\nFour") == ["One.", "Two?", "Three!", "Four"])
    #expect(Spoken.sentences("Version 1.2 is out. e.g.this stays") == ["Version 1.2 is out.", "e.g.this stays"])
    #expect(Spoken.sentences("好的。再见！") == ["好的。", "再见！"])
    #expect(Spoken.sentences("") == [])
  }

  @Test func matchesAppleVoicesSpeed() {
    #expect(Reader.rate(0.75) == 0.75)
    #expect(Reader.rate(1) == 1)
    #expect(abs(Reader.rate(1.5) - 7.0 / 6) < 0.0001)
    #expect(Reader.rate(4) == 2)
  }
}
