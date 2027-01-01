import Testing

@testable import O2Core

struct LinesTests {
  private func rest(_ old: String, _ new: String) -> String? {
    Lines.commonEnd(Array(old.utf16), Array(new.utf16)).map { String(decoding: Array(new.utf16)[$0...], as: UTF16.self) }
  }

  @Test func whatFollowsAFoldIsFound() {
    #expect(rest("Worked >\nDone.\n", "Worked v\nRan tests\nDone.\n") == "Done.\n")
    #expect(rest("Worked v\nRan tests\nDone.\n", "Worked >\nDone.\n") == "Done.\n")
  }

  @Test func itStartsWithAWholeLine() {
    // "s\n" ends both of the lines that differ.
    #expect(rest("3 steps\nDone.", "3 steps\nTwo tests\nDone.") == "Done.")
  }

  @Test func nothingFollows() {
    #expect(rest("Worked >", "Worked v") == "")
    #expect(rest("Same\n", "Same\n") == nil)
  }
}
