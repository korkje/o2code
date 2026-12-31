import Foundation
import Testing

@testable import Composer

/// Cases from T3's composerTrigger.test.ts.

private func detect(_ text: String, at cursor: Int? = nil) -> Trigger? {
  Trigger.detect(text as NSString, at: cursor ?? text.utf16.count)
}

private func expected(_ kind: Trigger.Kind, _ query: String, from: String, in text: String) -> Trigger {
  Trigger(kind: kind, query: query, range: NSRange(location: from.utf16.count, length: text.utf16.count - from.utf16.count))
}

@Suite struct TriggerTests {
  @Test func opensAfterUnicodeSpace() {
    let cases: [(String, Trigger.Kind, String)] = [
      ("@src", .path, "src"), ("#123", .pullRequest, "123"), ("$review", .skill, "review"), ("/model", .slash, "model"),
    ]
    for (token, kind, query) in cases {
      let prefix = "日本語\u{3000}"
      #expect(detect(prefix + token) == expected(kind, query, from: prefix, in: prefix + token))
    }
  }

  @Test(arguments: ["Run /tmp/build.sh", "/etc/hosts", "https://example.com/review", "@app/_components/table.tsx:266-271???",
    "Check @terminal-1:12", "See @app.ts:42.", "# Heading", "https://example.com/#123", "请看，#123，再看", "color:#fff", "foo#123",
    "价格，$5", "请用，:review，再看", "(@src/app.ts)", "foo(@bar"])
  func staysClosed(_ text: String) {
    #expect(detect(text) == nil)
  }

  @Test(arguments: ["budget $9.99", "予算 ￥１００", "price $١٬٢٣٤٫٥٠", "[budget $50]", "*about $20/month*", "**Total: $5**",
    "~~was $10~~", "it costs \"around $5k\"", "it costs “around $5k”", "budget $5k…", "es kostet „rund €50“", "es kostet »rund €50«",
    "a £1.2bn", "about $40mn", "worth $3tn.", "only $5+tax", "£20+VAT/month", "at 12:30", "smile :)", "pause :..."])
  func moneyIsNotASkill(_ text: String) {
    #expect(detect(text) == nil)
  }

  @Test(arguments: ["$", ":", ":2fa", ":123"])
  func skillPrefixes(_ text: String) {
    #expect(detect(text)?.kind == .skill)
    #expect(detect(text)?.query == String(text.dropFirst()))
  }

  @Test func ranges() {
    #expect(detect("/model") == expected(.slash, "model", from: "", in: "/model"))
    #expect(detect("Use /review") == expected(.slash, "review", from: "Use ", in: "Use /review"))
    #expect(detect("Compare #8737", at: 13) == expected(.pullRequest, "8737", from: "Compare ", in: "Compare #8737"))
    #expect(detect("Use :review") == expected(.skill, "review", from: "Use ", in: "Use :review"))
  }

  @Test func fullWidthPunctuationStartsAMention() {
    for (text, query) in [("请看，#", ""), ("请看，#123", "123"), ("请看，#123，#456", "456")] {
      let before = String(text[..<text.lastIndex(of: "#")!])
      #expect(detect(text) == expected(.pullRequest, query, from: before, in: text))
    }
    #expect(detect("请用，$review") == expected(.skill, "review", from: "请用，", in: "请用，$review"))
    #expect(detect("请看，@src") == expected(.path, "src", from: "请看，", in: "请看，@src"))
    #expect(detect("请看，@src/a.ts，@b") == expected(.path, "b", from: "请看，@src/a.ts，", in: "请看，@src/a.ts，@b"))
    #expect(detect("@docs/说明，草稿")?.query == "docs/说明，草稿")
  }

  @Test func parenthesisOpensAMention() {
    #expect(detect("see (@src") == expected(.path, "src", from: "see (", in: "see (@src"))
    #expect(detect("(@app/(home)/a.ts")?.query == "app/(home)/a.ts")
  }

  @Test func staysOutOfCode() {
    #expect(Trigger.inCode("run `@a", at: 7))
    #expect(Trigger.inCode("```\n@a", at: 6))
    #expect(!Trigger.inCode("`x` @a", at: 6))
    #expect(!Trigger.inCode("```\ncode\n```\n@a", at: 15))
  }

  @Test func longTextFindsTheLastSpace() {
    for before in [1, 1023, 1024, 2049] {
      let prefix = String(repeating: "b", count: before) + " "
      #expect(detect(prefix + "@" + String(repeating: "a", count: 2048))?.range.location == prefix.utf16.count)
    }
  }
}
