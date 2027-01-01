import Foundation

/// T3's `isTestChangedFile` (packages/shared/src/changedFileKind.ts): tests and what they run on, by
/// path alone. Lockfiles and build output are neither, wherever they lie.
nonisolated enum TestFiles {
  private static func match(_ string: String, _ pattern: String, anyCase: Bool = false) -> Bool {
    string.range(of: pattern, options: anyCase ? [.regularExpression, .caseInsensitive] : .regularExpression) != nil
  }

  private static let generatedFiles: Set = [
    ".terraform.lock.hcl", "bun.lock", "bun.lockb", "cargo.lock", "composer.lock", "deno.lock", "flake.lock", "gemfile.lock", "go.sum",
    "go.work.sum", "gradle.lockfile", "mix.lock", "module.bazel.lock", "npm-shrinkwrap.json", "package-lock.json", "package.resolved",
    "packages.lock.json", "pdm.lock", "pipfile.lock", "pixi.lock", "pnpm-lock.yaml", "podfile.lock", "poetry.lock", "pubspec.lock", "uv.lock",
    "yarn.lock",
  ]
  private static let generatedName =
    #"(^zz_generated\.|\.generated\.|\.gen\.|\.(g|freezed)\.dart$|\.designer\.cs$|\.g(\.i)?\.cs$|\.pb\.((gw|validate)\.)?go$|\.connect\.go$|_easyjson\.go$|\.sql\.go$|_templ\.go$|\.twirp\.go$|_generated\.(go|h|rs|swift|dart)$|\.(pb|grpc)\.swift$|\.pb(grpc|enum|json|server)?\.dart$|_pb2(_grpc)?\.pyi?$|_pb\.(js|ts|d\.ts|rb)$|\.pb-c\.[ch]$|\.pb\.(cc|h)$|\.min\.(js|css)$|\.([cm]?js|jsx|d\.[cm]?ts|css)\.map$)"#
  private static let generatedDirs: Set = ["__generated__", "_generated", "generated"]
  private static let mockDirs: Set = [
    "__fixtures__", "__mocks__", "__snapshots__", "fakes", "fixture", "fixtures", "mock", "mocks", "stubs", "testdata", "testfixtures",
  ]
  private static let testDirs: Set = ["__tests__", "__test__", "cypress", "e2e", "evals", "spec", "specs", "test", "tests"]
  private static let testName =
    #"(\.(test|spec|e2e|eval|stories)\.[^.]+$|\.(test|spec)-d\.[cm]?[jt]sx?$|\.(cy|story)\.[cm]?[jt]sx?$|_tests?\.[^.]+$|_spec\.(?!(mdx?|markdown|rst|adoc|txt)$)[^.]+$|^test_.+\.py$|^tests\.(py|rs)$|\.tftest\.(hcl|json)$|^conftest\.py$|^(vitest|jest)\.setup\.[^.]+$|\.bats$|\.feature$|\.robot$|\.tests\.ps1$)"#

  static func isTest(_ path: String) -> Bool {
    var segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    let name = segments.popLast() ?? ""
    let dirs = segments.map { $0.lowercased() }
    if generatedFiles.contains(name.lowercased()) || match(name, generatedName, anyCase: true) || name == "wire_gen.go"
      || dirs.contains(where: generatedDirs.contains)
    {
      return false
    }
    // Mocks, fixtures and snapshots.
    if match(name, #"(\.snap$|\.(mocks?|fixtures?|stubs?|fakes?)\.[^.]+$|_(mocks?|fakes?)\.go$)"#, anyCase: true)
      || match(name, #"\.(approved|verified)\.(cs|csv|html|json|md|sql|txt|xml|ya?ml)$"#)
      || match(name, #"^([Mm]ocks?|[Ff]ixtures?|[Ss]tubs?|[Ff]akes?)([-_.A-Z]|$)"#)
      || match(name, #"^test[-_]?fixtures?\.(?:[cm]?[jt]s|[jt]sx)$"#, anyCase: true) || dirs.contains(where: mockDirs.contains)
    {
      return true
    }
    let isCpp = match(name, #"\.(cc|cpp|cxx|mm|h|hpp)$"#, anyCase: true)
    return match(name, testName, anyCase: true) || match(name, #"((Tests?|Spec)\.(java|kt|kts|scala|groovy|cs|php|swift|m)|Tests?\.mm)$"#)
      || match(name, #"^(test|spec)\.([cm]?[jt]s|[jt]sx)$"#, anyCase: true) || dirs.contains(where: testDirs.contains)
      || segments.contains { match($0, #"\.(?:[A-Z][A-Za-z0-9]*)?Tests?$"#) }
      || match(path, #"(^|/)src/[a-z]\w*Test/(?:(?:assets|groovy|java|kotlin|res|resources|scala)/|AndroidManifest\.xml$)"#)
      || match(path, #"[^/]Tests/.*\.(?:swift|mm?|h|plist)$"#)
      || isCpp
        && (match(name, #"_unittests?\.[^.]+$"#, anyCase: true) || dirs.contains("unittests")
          || match(name, #"Tests?\.(cc|cpp|cxx)$"#) && dirs.contains { match($0, #"^(ut|ft|unittests|localtests)_"#) })
  }
}
