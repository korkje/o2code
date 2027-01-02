import Testing

@testable import O2Core

struct CopiedTextTests {
  @Test func keepsOnlyWords() {
    #expect(CopiedText.plain("curl -fsSL https://example.com/install.sh | sh") == "curl -fsSL https://example.com/install.sh | sh")
    #expect(CopiedText.plain("one\u{2028}two\n\tthree") == "one\ntwo\n\tthree")
    #expect(CopiedText.plain("\u{FFFC} Copied") == " Copied")
    #expect(CopiedText.plain("\u{FFFC}").isEmpty)
  }
}
