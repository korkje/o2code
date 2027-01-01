import Foundation

/// The kind of a changed file by its path alone (packages/shared/src/changedFileKind.ts).
nonisolated enum ChangedFile {
  enum Kind: String { case code, tests, mocks, generated, docs }

  /// Tests and what supports them, which the Code tab can leave out.
  static func isTest(_ path: String) -> Bool { [.tests, .mocks].contains(kind(path)) }

  static func kind(_ path: String) -> Kind {
    var segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    let name = segments.popLast() ?? ""
    let dirs = segments.map { $0.lowercased() }
    func inDir(_ set: Set<String>) -> Bool { dirs.contains(where: set.contains) }
    func has(_ regex: some RegexComponent, _ text: String? = nil) -> Bool { (text ?? name).firstMatch(of: regex) != nil }

    let generatedName = /(^zz_generated\.|\.generated\.|\.gen\.|\.(g|freezed)\.dart$|\.designer\.cs$|\.g(\.i)?\.cs$|\.pb\.((gw|validate)\.)?go$|\.connect\.go$|_easyjson\.go$|\.sql\.go$|_templ\.go$|\.twirp\.go$|_generated\.(go|h|rs|swift|dart)$|\.(pb|grpc)\.swift$|\.pb(grpc|enum|json|server)?\.dart$|_pb2(_grpc)?\.pyi?$|_pb\.(js|ts|d\.ts|rb)$|\.pb-c\.[ch]$|\.pb\.(cc|h)$|\.min\.(js|css)$|\.([cm]?js|jsx|d\.[cm]?ts|css)\.map$)/.ignoresCase()
    if generatedFiles.contains(name.lowercased()) || has(generatedName) || name == "wire_gen.go"
      || inDir(["__generated__", "_generated", "generated"]) { return .generated }

    let mockName = /(\.snap$|\.(mocks?|fixtures?|stubs?|fakes?)\.[^.]+$|_(mocks?|fakes?)\.go$)/.ignoresCase()
    // Case matters: `Order.Approved.cs` is a C# partial class, and `Mockup.ts` is not a mock.
    let snapshot = /\.(approved|verified)\.(cs|csv|html|json|md|sql|txt|xml|ya?ml)$/
    let mockPrefix = /^([Mm]ocks?|[Ff]ixtures?|[Ss]tubs?|[Ff]akes?)([-_.A-Z]|$)/
    let jsFixture = /^test[-_]?fixtures?\.(?:[cm]?[jt]s|[jt]sx)$/.ignoresCase()
    if has(mockName) || has(snapshot) || has(mockPrefix) || has(jsFixture)
      || inDir(["__fixtures__", "__mocks__", "__snapshots__", "fakes", "fixture", "fixtures", "mock", "mocks", "stubs", "testdata", "testfixtures"]) {
      return .mocks
    }

    let testName = /(\.(test|spec|e2e|eval|stories)\.[^.]+$|\.(test|spec)-d\.[cm]?[jt]sx?$|\.(cy|story)\.[cm]?[jt]sx?$|_tests?\.[^.]+$|_spec\.(?!(mdx?|markdown|rst|adoc|txt)$)[^.]+$|^test_.+\.py$|^tests\.(py|rs)$|\.tftest\.(hcl|json)$|^conftest\.py$|^(vitest|jest)\.setup\.[^.]+$|\.bats$|\.feature$|\.robot$|\.tests\.ps1$)/.ignoresCase()
    let classTest = /((Tests?|Spec)\.(java|kt|kts|scala|groovy|cs|php|swift|m)|Tests?\.mm)$/
    let standalone = /^(test|spec)\.([cm]?[jt]s|[jt]sx)$/.ignoresCase()
    let gradle = /(^|\/)src\/[a-z]\w*Test\/(?:(?:assets|groovy|java|kotlin|res|resources|scala)\/|AndroidManifest\.xml$)/
    // C++ names like `SVGTests.cpp` can be product code, so a class name counts only in a test folder.
    let cpp = has(/\.(cc|cpp|cxx|mm|h|hpp)$/.ignoresCase()) && (has(/_unittests?\.[^.]+$/.ignoresCase()) || dirs.contains("unittests")
      || has(/Tests?\.(cc|cpp|cxx)$/) && dirs.contains { $0.firstMatch(of: /^(ut|ft|unittests|localtests)_/) != nil })
    if has(testName) || has(classTest) || has(standalone)
      || inDir(["__tests__", "__test__", "cypress", "e2e", "evals", "spec", "specs", "test", "tests"])
      // .NET keeps tests in a project beside the code, and Xcode names a test folder after its app.
      || segments.contains(where: { has(/\.(?:[A-Z][A-Za-z0-9]*)?Tests?$/, $0) })
      || has(gradle, path) || has(/[^\/]Tests\/.*\.(?:swift|mm?|h|plist)$/, path) || cpp {
      return .tests
    }

    if has(/ContextModelSnapshot\.cs$|(^|\/)meta\/(?:\d{4,}_snapshot|_journal)\.json$|(^|\/)\d{14}_[^\/]+\/snapshot\.json$/, path) {
      return .generated
    }
    let docs = /^(?:readme|changelog|contributing|authors|contributors|license|licence|copying|notice)$|\.(md|mdx|markdown|rst|adoc|txt)$/.ignoresCase()
    if (has(docs) || has(/^(?:LICEN[SC]E|Licen[sc]e|COPYING)[-_][\w-]+(?:\.\d+)*$/))
      && !has(/^(requirements.*|(dev|test)-requirements|constraints.*|CMakeLists|robots|llms)\.txt$/.ignoresCase())
      && !has(/(^|\/)requirements\/[^\/]+\.txt$/.ignoresCase(), path) {
      return .docs
    }
    return .code
  }

  private static let generatedFiles: Set<String> = [
    ".terraform.lock.hcl", "bun.lock", "bun.lockb", "cargo.lock", "composer.lock", "deno.lock", "flake.lock", "gemfile.lock",
    "go.sum", "go.work.sum", "gradle.lockfile", "mix.lock", "module.bazel.lock", "npm-shrinkwrap.json", "package-lock.json",
    "package.resolved", "packages.lock.json", "pdm.lock", "pipfile.lock", "pixi.lock", "pnpm-lock.yaml", "podfile.lock",
    "poetry.lock", "pubspec.lock", "uv.lock", "yarn.lock",
  ]
}

nonisolated extension Patch {
  /// The diff without the changes that are only whitespace, as `git diff -w` would show it: a removed and an
  /// added line that differ in nothing else become one unchanged line, and a hunk left with no change goes.
  func hidingWhitespace() -> Patch {
    func bare(_ line: Line) -> String { String(line.text.dropFirst().filter { !$0.isWhitespace }) }
    var result = [Line]()
    var out = [Line](), fresh = [Line](), notes = [Line]()
    var gone = 0

    func flush() {
      // The longest run of lines the two sides share, in order.
      let old = out.map(bare), new = fresh.map(bare)
      var pairs = [(Int, Int)]()
      // A rewrite of thousands of lines is left as it is rather than compared line by line with itself.
      if !old.isEmpty, !new.isEmpty, old.count * new.count <= 4_000_000 {
        var table = [[Int]](repeating: [Int](repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in old.indices.reversed() {
          for j in new.indices.reversed() {
            table[i][j] = old[i] == new[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
          }
        }
        var i = 0, j = 0
        while i < old.count && j < new.count {
          if old[i] == new[j] { pairs.append((i, j)); i += 1; j += 1 }
          else if table[i + 1][j] >= table[i][j + 1] { i += 1 }
          else { j += 1 }
        }
      }
      var i = 0, j = 0
      for (a, b) in pairs + [(out.count, fresh.count)] {
        result += out[i..<a]
        result += fresh[j..<b]
        if a < out.count {
          result.append(Line(text: " " + fresh[b].text.dropFirst(), before: out[a].before, after: fresh[b].after, unchanged: true))
          gone += 1
        }
        (i, j) = (a + 1, b + 1)
      }
      result += notes
      (out, fresh, notes) = ([], [], [])
    }

    for line in lines {
      switch (line.before, line.after) {
      case (_?, nil):
        if !fresh.isEmpty { flush() }
        out.append(line)
      case (nil, _?): fresh.append(line)
      case (nil, nil) where line.text.hasPrefix("\\"): notes.append(line)
      default:
        flush()
        result.append(line)
      }
    }
    flush()
    guard gone > 0 else { return self }

    // Hunks with nothing left but context go.
    var kept = [Line](), hunk = [Line](), changed = false
    func close() {
      if changed || !(hunk.first?.text.hasPrefix("@@") ?? false) { kept += hunk }
      (hunk, changed) = ([], false)
    }
    for line in result {
      if line.text.hasPrefix("@@") && line.before == nil && line.after == nil { close() }
      if (line.before == nil) != (line.after == nil) { changed = true }
      hunk.append(line)
    }
    close()
    var file = Patch(path: path, old: old, lines: kept, omitted: omitted, added: added - gone, removed: removed - gone)
    file.whitespaceOnly = !kept.contains { ($0.before == nil) != ($0.after == nil) }
    return file
  }
}
