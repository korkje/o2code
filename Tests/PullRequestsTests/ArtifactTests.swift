import Foundation
import T3Kit
import Testing
@testable import PullRequests

@Suite struct ArtifactTests {
  private func detail(_ changes: [String: JSON] = [:]) -> JSON {
    (["provider": "github", "url": "https://github.com/o/r/pull/42", "capabilities": ["artifacts": true]] as JSON).adding(changes)
  }

  @Test func theTabShowsWhereT3ShowsIt() {
    #expect(Artifact.page(detail())?.absoluteString == "https://github.com/o/r/pull/42/artifacts")
    #expect(Artifact.page(detail(["url": "https://github.com/o/r/pull/42/"]))?.absoluteString == "https://github.com/o/r/pull/42/artifacts")
    // The host has to say it has them, and only github.com has a page for them.
    #expect(Artifact.page(detail(["capabilities": ["diff": true]])) == nil)
    #expect(Artifact.page(detail(["capabilities": ["artifacts": false]])) == nil)
    #expect(Artifact.page(detail(["provider": "gitlab"])) == nil)
    #expect(Artifact.page(detail(["url": "https://github.example.com/o/r/pull/42"])) == nil)
    #expect(Artifact.page(.null) == nil)
  }

  @Test func theDocumentKeepsThePageInItsFrame() throws {
    let html = #"<script>alert("a & b")</script>"></iframe><script>top.location="x"</script>"#
    let document = Artifact.document(html)
    #expect(document.contains(#"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; "#
      + #"style-src 'unsafe-inline'; img-src data: blob:; font-src data:; worker-src 'none'; form-action 'none'; base-uri 'none'">"#))
    #expect(document.contains(#"<iframe sandbox="allow-scripts" referrerpolicy="no-referrer" srcdoc=""#))
    // Nothing in the page can end the attribute it is written in.
    let start = try #require(document.range(of: "srcdoc=\""))
    let end = try #require(document.range(of: "\"", range: start.upperBound..<document.endIndex))
    let inside = document[start.upperBound..<end.lowerBound]
    #expect(inside == "&lt;script>alert(&quot;a &amp; b&quot;)&lt;/script>&quot;>&lt;/iframe>&lt;script>top.location=&quot;x&quot;&lt;/script>")
    #expect(document.hasSuffix(#"border:0;background:#fff"></iframe>"#))
  }

  @Test func aCombiningMarkDoesNotCarryAQuotePast() {
    #expect(Artifact.document("\"\u{301}&\u{338}").contains("srcdoc=\"&quot;\u{301}&amp;\u{338}\""))
  }

  @Test func theWebViewGoesNowhere() {
    let blank = URL(string: "about:blank")!, inner = URL(string: "about:srcdoc")!
    #expect(Artifact.allows(blank, mainFrame: true, first: true))
    #expect(Artifact.allows(inner, mainFrame: false, first: false))
    #expect(Artifact.allows(blank, mainFrame: false, first: false))
    // A reload, or leaving the page around the frame.
    #expect(!Artifact.allows(blank, mainFrame: true, first: false))
    for address in ["https://example.invalid/", "http://127.0.0.1/", "file:///etc/hosts", "data:text/html,x", "mailto:a@example.invalid", "custom:run"] {
      #expect(!Artifact.allows(URL(string: address), mainFrame: true, first: true))
      #expect(!Artifact.allows(URL(string: address), mainFrame: false, first: false))
    }
    #expect(!Artifact.allows(nil, mainFrame: false, first: false))
  }
}
