import Testing

import O2Core

@Suite struct HighlighterTests {
  /// Each token as `kind:text`.
  private func read(_ source: String, _ name: String) -> [String] {
    let language = Syntax.Language.named(name)!
    let lines = source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    return zip(lines, Syntax.tokens(lines: lines, language)).flatMap { line, tokens in
      tokens.map { "\($0.kind):\(String(decoding: Array(line.utf16)[$0.range], as: UTF16.self))" }
    }
  }

  @Test func readsSwift() {
    #expect(read("let a: Int = 0x1F // note", "swift") == ["keyword:let", "type:Int", "number:0x1F", "comment:// note"])
    #expect(read("@Test func go() {}", "swift") == ["attribute:@Test", "keyword:func", "function:go"])
    #expect(read("/* a /* b */ still */ var", "swift") == ["comment:/* a /* b */ still */", "keyword:var"])
    #expect(read("\"\"\"\n// inside\n\"\"\" + x", "swift") == ["string:\"\"\"", "string:// inside", "string:\"\"\""])
    #expect(read("value.default", "swift").isEmpty)
  }

  @Test func carriesCommentsAndStringsOverLines() {
    #expect(read("a /* one\ntwo */ return", "ts") == ["comment:/* one", "comment:two */", "keyword:return"])
    #expect(read("const s = `a\nb` + 1", "ts") == ["keyword:const", "string:`a", "string:b`", "number:1"])
  }

  @Test func tellsTagsFromComparisons() {
    #expect(read("return <Button on={a < b}>", "tsx") == ["keyword:return", "tag:Button"])
    #expect(read("if (count < limit) {}", "tsx") == ["keyword:if"])
  }

  @Test func readsOtherLanguages() {
    #expect(read("def add(a):  # sum\n  return 'x'", "py") == ["keyword:def", "function:add", "comment:# sum", "keyword:return", "string:'x'"])
    #expect(read("fn main<'a>() {}", "rs") == ["keyword:fn", "attribute:'a"])
    #expect(read("\"name\": \"harbor\",", "json") == ["property:\"name\"", "string:\"harbor\""])
    #expect(read("  retries: 3 # times", "yaml") == ["property:retries", "number:3", "comment:# times"])
    #expect(read("key: |\n  text: not a key\nnext: true", "yaml") == ["property:key", "string:  text: not a key", "property:next", "keyword:true"])
    #expect(read("[server]\nport = 80", "toml") == ["heading:[server]", "property:port", "number:80"])
    #expect(read("SELECT * FROM notes -- all", "sql") == ["keyword:SELECT", "keyword:FROM", "comment:-- all"])
    #expect(read("echo \"$HOME\" # where", "sh") == ["keyword:echo", "string:\"$HOME\"", "comment:# where"])
    #expect(read("a#b", "sh").isEmpty)
    #expect(read(".card { color: #fff; }", "css") == ["type:.card", "property:color", "number:#fff"])
  }

  @Test func readsMarkupWithScripts() {
    #expect(read("<a href=\"x\">y</a>", "html") == ["tag:a", "attribute:href", "string:\"x\"", "tag:a"])
    #expect(read("<script>\nconst a = 1\n</script>", "html") == ["tag:script", "keyword:const", "number:1", "tag:script"])
  }

  @Test func readsFencesInMarkdown() {
    #expect(read("# Title\n```ts\nconst a\n```\n- `x`", "md") == ["heading:# Title", "comment:```ts", "keyword:const", "comment:```", "keyword:-", "string:`x`"])
  }

  @Test func knowsFilesByName() {
    #expect(Syntax.Language.of(path: "a/b/Package.swift")?.name == "swift")
    #expect(Syntax.Language.of(path: "Dockerfile")?.name == "shell")
    #expect(Syntax.Language.of(path: "Gemfile")?.name == "ruby")
    #expect(Syntax.Language.of(path: "notes") == nil)
  }

  @Test func leavesVeryLongLinesPlain() {
    #expect(read(String(repeating: "let ", count: 2_000), "swift").isEmpty)
  }
}
