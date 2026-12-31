import Foundation
import Testing

@testable import PullRequests

@Suite struct ProseTests {
  private func text(_ block: Prose.Block) -> String {
    switch block {
    case .paragraph(let text), .heading(_, let text): String(text.characters)
    case .code(let code): "code:\(code)"
    case .table(let rows): "table:" + rows.map { $0.map { String($0.characters) }.joined(separator: ",") }.joined(separator: ";")
    case .item(let marker, let depth, let text): "item\(depth):\(marker):\(String(text.characters))"
    case .quote(let inner): "quote[" + inner.map(self.text).joined(separator: "|") + "]"
    case .details(let summary, let inner): "details(\(summary))[" + inner.map(self.text).joined(separator: "|") + "]"
    case .picture(let url, let name): "picture:\(name):\(url.lastPathComponent)"
    case .rule: "rule"
    }
  }

  private func read(_ source: String) -> [String] { Prose.blocks(source).map(text) }

  private func links(_ blocks: [Prose.Block]) -> [String] {
    blocks.flatMap { block -> [String] in
      guard case .paragraph(let text) = block else { return [] }
      return text.runs.compactMap { $0.link?.absoluteString }
    }
  }

  @Test func hiddenCommentsStayOutButCodeIsKept() {
    #expect(read("<!-- marker -->\nSeen <!-- not --> here\n<!--\nlong\n-->\n`<!-- code -->`") == ["Seen  here", "<!-- code -->"])
    #expect(read("```html\n<!-- kept -->\n<b>x</b>\n```") == ["code:<!-- kept -->\n<b>x</b>"])
    #expect(read("<!-- never closed\nmore") == [])
  }

  @Test func tablesFromMarkdownAndHTML() {
    #expect(read("| A | B |\n|---|:-:|\n| 1 | `a\\|b` |\n| 2 |  |") == ["table:A,B;1,a|b;2,"])
    let html = """
      <table>
        <tr><th>Before</th><th>After</th></tr>
        <tr>
          <td><code>old</code></td>
          <td><b>new</b><br>line</td>
        </tr>
      </table>
      """
    #expect(read(html) == ["table:Before,After;old,new line"])
  }

  @Test func foldedSections() {
    let source = """
      Before
      <details>
      <summary><b>Outer</b> part</summary>

      - one
      - two
        <details><summary>Inner</summary>deep</details>

      </details>
      After
      """
    #expect(read(source) == ["Before", "details(Outer part)[item1:•:one|item1:•:two|details(Inner)[deep]]", "After"])
    #expect(read("<details>\nunclosed") == ["details(Details)[unclosed]"])
  }

  @Test func listsQuotesAndAlerts() {
    #expect(read("1. one\n2. two\n   - [x] done\n   - [ ] not\n\n> [!WARNING]\n> Careful\n\n# Title\n\n---") == [
      "item1:1.:one", "item1:2.:two", "item2:•:☑ done", "item2:•:☐ not", "quote[Warning\nCareful]", "Title", "rule",
    ])
    #expect(read("> a\n>> b") == ["quote[a|quote[b]]"])
  }

  @Test func lineBreaksAreKept() {
    #expect(read("one\ntwo<br>three\\\nfour") == ["one\ntwo\nthree\nfour"])
    #expect(read("Array<string> and a < b") == ["Array<string> and a < b"])
  }

  @Test func botMarkup() {
    let badge = """
      <p><a href="https://example.invalid/fix">
        <picture><source media="(prefers-color-scheme: dark)" srcset="https://example.invalid/d.svg"><img alt="Fix in Editor" src="https://example.invalid/l.svg"></picture>
      </a></p>
      <sub>Reply to retry</sub>
      """
    let blocks = Prose.blocks(badge)
    #expect(blocks.map(text) == ["Fix in Editor", "Reply to retry"])
    #expect(links(blocks) == ["https://example.invalid/fix"])
  }

  @Test func onlyTheHostsAttachmentsAreLoaded() throws {
    let kept = "https://github.com/user-attachments/assets/abc-123"
    #expect(read("![Shot](\(kept))") == ["picture:Shot:abc-123"])
    #expect(read("<img width=\"300\" alt=\"Shot\" src=\"\(kept)\" />") == ["picture:Shot:abc-123"])
    let other = Prose.blocks("![tracker](https://example.invalid/p.png)")
    #expect(other.map(text) == ["tracker"])
    #expect(links(other) == ["https://example.invalid/p.png"])
    #expect(Prose.isHostMedia(try #require(URL(string: "https://github.com/org/repo/assets/12/ab-c"))))
    #expect(!Prose.isHostMedia(try #require(URL(string: "http://github.com/user-attachments/assets/a"))))
    #expect(!Prose.isHostMedia(try #require(URL(string: "https://github.com/org/repo/issues/1"))))
  }

  @Test func bareAddressesAndNumbersAreLinks() throws {
    let base = try #require(URL(string: "https://host.invalid/org/repo"))
    let blocks = Prose.blocks("Fixes #12 (see https://host.invalid/a.) not `#13` or a#14, [#15](https://host.invalid/x)", base: base)
    #expect(links(blocks) == ["https://host.invalid/org/repo/issues/12", "https://host.invalid/a", "https://host.invalid/x"])
  }

  @Test func longBodiesAreFast() {
    let body = String(repeating: "A line with `code`, **bold** and #12.\n", count: 2000)
    let start = ContinuousClock.now
    _ = Prose.blocks(body, base: URL(string: "https://host.invalid/org/repo"))
    #expect(ContinuousClock.now - start < .seconds(2))
  }
}
