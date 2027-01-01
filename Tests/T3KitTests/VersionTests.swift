import T3Kit
import Testing

struct VersionTests {
  @Test(arguments: [
    ("0.1.18", false), ("0.1.17", false), ("0.1.19", true), ("v0.2.0", true), ("0.1.19-nightly.20261230.7045", true), ("0.1.18-nightly.1", false),
    ("1.0", true), ("development", false), ("", false),
  ])
  func tellsNewerFromTested(version: String, isNewer: Bool) { #expect(T3Version.isNewer(version, than: "0.1.18") == isNewer) }
}

@Test func knowsAnOlderVersion() {
  #expect(T3Version.isOlder("0.1.17", than: "0.1.18") && T3Version.isOlder("v0.1.17-nightly.4", than: "0.1.18"))
  #expect(!T3Version.isOlder("0.1.18-nightly.2", than: "0.1.18") && !T3Version.isOlder("0.2.0", than: "0.1.18") && !T3Version.isOlder("main", than: "0.1.18"))
}
