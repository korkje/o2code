import AppKit
import O2Core
import T3Kit
import Testing
@testable import PullRequests

@Suite struct DiffColorTests {
  private func file(_ path: String, _ hunks: String) throws -> Patch {
    try #require(Patch.parse("diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n" + hunks).first)
  }

  @Test func eachSideKeepsItsOwnOpenComment() throws {
    let file = try file("a.swift", """
    @@ -1,3 +1,3 @@
    -/* old
    +let a = 1
     let b = 2
    @@ -9 +9 @@
     let c = 3
    """)
    let kinds = file.colors().map { $0.map(\.kind) }
    #expect(kinds[0] == [])
    #expect(kinds[1] == [.comment])
    // The removed comment is not open on the new side.
    #expect(kinds[2] == [.keyword, .number])
    #expect(kinds[3] == [.keyword, .number])
    // Nor on either side of the next hunk.
    #expect(kinds[5] == [.keyword, .number])
  }

  @Test func coloursStartAfterTheNumberAndTheSign() throws {
    let file = try file("a.swift", "@@ -12345 +12345 @@\n-let a\n+var b")
    let (text, starts) = PatchText.render(file, marked: [2], slots: [1], colors: file.colors())
    let string = text.string as NSString
    for (row, word) in [(1, "let"), (2, "var")] {
      let line = string.substring(from: starts[row]) as NSString
      let found = line.range(of: word)
      var range = NSRange()
      let color = text.attribute(.foregroundColor, at: starts[row] + found.location, effectiveRange: &range) as? NSColor
      #expect(color == PatchText.ink(.keyword))
      #expect(range.length == 3)
    }
  }

  @Test func aFileInNoKnownLanguageStaysPlain() throws {
    #expect(try file("notes.xyz", "@@ -0,0 +1 @@\n+let a = 1").colors().isEmpty)
  }

  @Test func twentyThousandColouredLines() throws {
    let lines = (1...20_000).map { "+let value\($0) = \($0) // some text on the line" }.joined(separator: "\n")
    let file = try file("b.swift", "@@ -0,0 +1,20000 @@\n" + lines)
    var start = ContinuousClock.now
    let colors = file.colors()
    print("20k lines coloured in", ContinuousClock.now - start)
    #expect(ContinuousClock.now - start < .seconds(2))
    start = .now
    let (text, _) = PatchText.render(file, marked: [], colors: colors)
    print("and rendered with them in", ContinuousClock.now - start)
    #expect(ContinuousClock.now - start < .seconds(2))
    #expect(text.length > 500_000)
  }

  /// WCAG contrast of the text on a row's background, on the window's own background.
  private func contrast(_ foreground: NSColor, on fill: NSColor?) throws -> Double {
    func parts(_ color: NSColor) throws -> [Double] {
      let color = try #require(color.usingColorSpace(.sRGB))
      return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent].map(Double.init)
    }
    func over(_ top: [Double], _ bottom: [Double]) -> [Double] {
      (0..<3).map { top[$0] * top[3] + bottom[$0] * (1 - top[3]) } + [1]
    }
    func luminance(_ color: [Double]) -> Double {
      let linear = color.prefix(3).map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
      return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
    var background = try parts(.textBackgroundColor)
    if let fill { background = over(try parts(fill), background) }
    let a = luminance(over(try parts(foreground), background)), b = luminance(background)
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
  }

  @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
  func colouredCodeCanBeReadOnTheRows(_ name: NSAppearance.Name) throws {
    var worst = [String: Double]()
    var failure: Error?
    try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
      do {
        for kind in [Syntax.Kind.keyword, .type, .string, .number, .function, .attribute, .comment] {
          for row in [3, 1, 2, 4] {
            let value = try contrast(PatchText.ink(kind), on: PatchText.fill(row))
            worst["\(row)"] = min(worst["\(row)"] ?? 99, value)
          }
        }
      } catch { failure = error }
    }
    if let failure { throw failure }
    print(name.rawValue, "worst by row", worst)
    // Plain, added, removed and talked-about rows alike.
    #expect(worst.values.allSatisfy { $0 >= 3.5 })
  }
}
