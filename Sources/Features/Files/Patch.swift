import Foundation
import O2Core

/// One line of a patch.
nonisolated struct PatchLine: Sendable, Equatable {
  enum Change: Sendable { case context, add, delete }
  var change: Change
  /// The line number on each side. On the side the line is not on, the number of the next line there.
  var oldAt: Int
  var newAt: Int
  var text: String

  var old: Int? { change == .add ? nil : oldAt }
  var new: Int? { change == .delete ? nil : newAt }
}

nonisolated struct PatchHunk: Sendable, Equatable {
  /// The `@@` line.
  var header: String
  /// Indexes into the file's lines.
  var lines: Range<Int>

  /// What git names after the second `@@`, such as the enclosing function.
  var context: String {
    guard let end = header.range(of: "@@", range: header.index(header.startIndex, offsetBy: min(2, header.count))..<header.endIndex) else { return "" }
    return header[end.upperBound...].trimmingCharacters(in: .whitespaces)
  }
}

nonisolated struct PatchFile: Sendable, Equatable {
  enum Change: Sendable { case added, deleted, renamed, modified }
  var path: String
  /// The name before a rename.
  var oldPath: String?
  var change = Change.modified
  var lines: [PatchLine] = []
  var hunks: [PatchHunk] = []
  var additions = 0
  var deletions = 0
  var isBinary = false
  /// The server cut the patch off inside this file.
  var isTruncated = false
}

/// Reads unified diffs, as git writes them.
nonisolated enum Patch {
  static let truncationMarker = "\n\n[truncated]"

  static func parse(_ patch: String) -> [PatchFile] {
    var source = patch
    let isTruncated = source.hasSuffix(truncationMarker) || source.hasSuffix(truncationMarker + "\n")
    if isTruncated, let marker = source.range(of: truncationMarker, options: .backwards) { source.removeSubrange(marker.lowerBound...) }

    var files: [PatchFile] = []
    var file: PatchFile?
    // Lines a hunk still expects on each side. Inside a hunk, a line starting `---` is a removed line.
    var oldLeft = 0
    var newLeft = 0
    var oldAt = 0
    var newAt = 0
    var isCombined = false

    func close() {
      if var done = file {
        if done.change != .renamed { done.oldPath = nil }
        files.append(done)
      }
      file = nil
      oldLeft = 0
      newLeft = 0
      isCombined = false
    }
    func append(_ change: PatchLine.Change, _ text: Substring) {
      file?.lines.append(PatchLine(change: change, oldAt: oldAt, newAt: newAt, text: String(text)))
      if let count = file?.lines.count, file?.hunks.isEmpty == false { file!.hunks[file!.hunks.count - 1].lines = file!.hunks.last!.lines.lowerBound..<count }
      switch change {
      case .context:
        oldAt += 1
        newAt += 1
        oldLeft -= 1
        newLeft -= 1
      case .add:
        newAt += 1
        newLeft -= 1
        file?.additions += 1
      case .delete:
        oldAt += 1
        oldLeft -= 1
        file?.deletions += 1
      }
    }

    // Split on bytes: Swift reads "\r\n" as one character, which would hide the line break.
    for bytes in source.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false) {
      var line = Substring(decoding: bytes, as: UTF8.self)
      if line.hasSuffix("\r") { line = Substring(line.unicodeScalars.dropLast()) }

      if oldLeft > 0 || newLeft > 0 {
        let first = line.unicodeScalars.first
        if isCombined, !line.hasPrefix("diff "), !line.hasPrefix("@@") {
          let marks = line.unicodeScalars.prefix(2)
          let change: PatchLine.Change = marks.contains("-") ? .delete : marks.contains("+") ? .add : .context
          append(change, Substring(line.unicodeScalars.dropFirst(2)))
          continue
        }
        switch first {
        case "+" where newLeft > 0:
          append(.add, Substring(line.unicodeScalars.dropFirst()))
          continue
        case "-" where oldLeft > 0:
          append(.delete, Substring(line.unicodeScalars.dropFirst()))
          continue
        case " " where oldLeft > 0 && newLeft > 0, nil where oldLeft > 0 && newLeft > 0:
          append(.context, Substring(line.unicodeScalars.dropFirst()))
          continue
        case "\\":
          continue
        default:
          oldLeft = 0
          newLeft = 0
        }
      }

      if line.hasPrefix("diff --git ") {
        close()
        let (old, new) = gitPaths(line.dropFirst("diff --git ".count))
        file = PatchFile(path: new, oldPath: old)
      } else if line.hasPrefix("diff --cc ") || line.hasPrefix("diff --combined ") {
        close()
        file = PatchFile(path: unquote(line.split(separator: " ", maxSplits: 2).last ?? ""))
        isCombined = true
      } else if line.hasPrefix("@@") {
        guard file != nil, let ranges = hunkRanges(line) else { continue }
        (oldAt, oldLeft) = (ranges.oldStart, ranges.oldCount)
        (newAt, newLeft) = (ranges.newStart, ranges.newCount)
        // A side with no lines names the line before the change.
        if oldLeft == 0 { oldAt += 1 }
        if newLeft == 0 { newAt += 1 }
        let count = file!.lines.count
        file!.hunks.append(PatchHunk(header: String(line), lines: count..<count))
      } else if line.hasPrefix("--- ") {
        // Without a `diff --git` line this starts the next file.
        if file == nil || file?.hunks.isEmpty == false {
          close()
          file = PatchFile(path: "")
        }
        if let path = sidePath(line.dropFirst(4)) {
          file?.oldPath = path
          if file?.path.isEmpty == true { file?.path = path }
        } else {
          file?.change = .added
        }
      } else if line.hasPrefix("+++ ") {
        if let path = sidePath(line.dropFirst(4)) { file?.path = path } else { file?.change = .deleted }
      } else if line.hasPrefix("new file mode") {
        file?.change = .added
      } else if line.hasPrefix("deleted file mode") {
        file?.change = .deleted
      } else if line.hasPrefix("rename from ") {
        file?.oldPath = unquote(line.dropFirst("rename from ".count))
        file?.change = .renamed
      } else if line.hasPrefix("rename to ") {
        file?.path = unquote(line.dropFirst("rename to ".count))
      } else if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
        file?.isBinary = true
      }
    }
    close()
    if isTruncated, !files.isEmpty { files[files.count - 1].isTruncated = true }
    return files
  }

  /// `-12,3 +14 @@` of a hunk header. A combined diff has three ranges; the first and last count.
  private static func hunkRanges(_ line: Substring) -> (oldStart: Int, oldCount: Int, newStart: Int, newCount: Int)? {
    func range(_ part: Substring) -> (Int, Int)? {
      let numbers = part.dropFirst().split(separator: ",")
      guard let start = numbers.first.flatMap({ Int($0) }) else { return nil }
      return (start, numbers.count > 1 ? Int(numbers[1]) ?? 0 : 1)
    }
    let parts = line.split(separator: " ").dropFirst().prefix { !$0.hasPrefix("@@") }
    guard let old = parts.first(where: { $0.hasPrefix("-") }).flatMap(range), let new = parts.last(where: { $0.hasPrefix("+") }).flatMap(range) else {
      return nil
    }
    return (old.0, old.1, new.0, new.1)
  }

  private static func sidePath(_ text: Substring) -> String? {
    // git ends a name that has spaces with a tab.
    let path = unquote(text.prefix { $0 != "\t" })
    if path == "/dev/null" { return nil }
    return path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
  }

  /// The two names of `diff --git a/x b/y`. Later lines say them better when they are there.
  private static func gitPaths(_ text: Substring) -> (String, String) {
    func strip(_ path: String) -> String { path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path }
    if text.hasSuffix("\""), let split = text.range(of: " \"", options: .backwards) {
      return (strip(unquote(text[..<split.lowerBound])), strip(unquote(text[text.index(after: split.lowerBound)...])))
    }
    // Names with spaces make the middle unclear. It is the middle when both names are the same.
    let characters = Array(text)
    let middle = characters.count / 2
    if characters.count % 2 == 1, characters[middle] == " " {
      let (old, new) = (strip(String(characters[..<middle])), strip(String(characters[(middle + 1)...])))
      if old == new { return (old, new) }
    }
    guard let split = text.range(of: " b/", options: .backwards) else { return (strip(String(text)), strip(String(text))) }
    return (strip(String(text[..<split.lowerBound])), String(text[split.upperBound...]))
  }

  /// git puts names with unusual characters in C quotes, with bytes as `\303\251`.
  static func unquote(_ text: some StringProtocol) -> String {
    guard text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") else { return String(text) }
    var bytes: [UInt8] = []
    var rest = text.utf8.dropFirst().dropLast()[...]
    let escapes: [UInt8: UInt8] = [
      UInt8(ascii: "a"): 7, UInt8(ascii: "b"): 8, UInt8(ascii: "f"): 12, UInt8(ascii: "n"): 10, UInt8(ascii: "r"): 13,
      UInt8(ascii: "t"): 9, UInt8(ascii: "v"): 11,
    ]
    while let byte = rest.popFirst() {
      guard byte == UInt8(ascii: "\\"), let next = rest.popFirst() else {
        bytes.append(byte)
        continue
      }
      if next >= UInt8(ascii: "0"), next <= UInt8(ascii: "7") {
        var value = Int(next - UInt8(ascii: "0"))
        for _ in 0..<2 {
          guard let digit = rest.first, digit >= UInt8(ascii: "0"), digit <= UInt8(ascii: "7") else { break }
          value = value * 8 + Int(digit - UInt8(ascii: "0"))
          rest = rest.dropFirst()
        }
        bytes.append(UInt8(truncatingIfNeeded: value))
      } else {
        bytes.append(escapes[next] ?? next)
      }
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  // MARK: Review order, as T3's shared diffFileOrder and changedFileKind

  enum FileKind: Sendable { case code, tests, mocks, generated, docs }

  static func kind(of path: String) -> FileKind {
    var segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    let name = segments.popLast() ?? ""
    let directories = segments.map { $0.lowercased() }
    func matches(_ pattern: String, _ text: String, ignoringCase: Bool = false) -> Bool {
      text.range(of: pattern, options: ignoringCase ? [.regularExpression, .caseInsensitive] : .regularExpression) != nil
    }
    func within(_ names: Set<String>) -> Bool { directories.contains(where: names.contains) }

    let generatedFiles: Set = [
      ".terraform.lock.hcl", "bun.lock", "bun.lockb", "cargo.lock", "composer.lock", "deno.lock", "flake.lock", "gemfile.lock",
      "go.sum", "go.work.sum", "gradle.lockfile", "mix.lock", "module.bazel.lock", "npm-shrinkwrap.json", "package-lock.json",
      "package.resolved", "packages.lock.json", "pdm.lock", "pipfile.lock", "pixi.lock", "pnpm-lock.yaml", "podfile.lock",
      "poetry.lock", "pubspec.lock", "uv.lock", "yarn.lock",
    ]
    let generatedName =
      #"(^zz_generated\.|\.generated\.|\.gen\.|\.(g|freezed)\.dart$|\.designer\.cs$|\.g(\.i)?\.cs$|\.pb\.((gw|validate)\.)?go$|\.connect\.go$|_easyjson\.go$|\.sql\.go$|_templ\.go$|\.twirp\.go$|_generated\.(go|h|rs|swift|dart)$|\.(pb|grpc)\.swift$|\.pb(grpc|enum|json|server)?\.dart$|_pb2(_grpc)?\.pyi?$|_pb\.(js|ts|d\.ts|rb)$|\.pb-c\.[ch]$|\.pb\.(cc|h)$|\.min\.(js|css)$|\.([cm]?js|jsx|d\.[cm]?ts|css)\.map$)"#
    if generatedFiles.contains(name.lowercased()) || matches(generatedName, name, ignoringCase: true) || name == "wire_gen.go"
      || within(["__generated__", "_generated", "generated"])
    {
      return .generated
    }
    if matches(#"(\.snap$|\.(mocks?|fixtures?|stubs?|fakes?)\.[^.]+$|_(mocks?|fakes?)\.go$)"#, name, ignoringCase: true)
      || matches(#"\.(approved|verified)\.(cs|csv|html|json|md|sql|txt|xml|ya?ml)$"#, name)
      || matches(#"^([Mm]ocks?|[Ff]ixtures?|[Ss]tubs?|[Ff]akes?)([-_.A-Z]|$)"#, name)
      || matches(#"^test[-_]?fixtures?\.([cm]?[jt]s|[jt]sx)$"#, name, ignoringCase: true)
      || within(["__fixtures__", "__mocks__", "__snapshots__", "fakes", "fixture", "fixtures", "mock", "mocks", "stubs", "testdata", "testfixtures"])
    {
      return .mocks
    }
    let testName =
      #"(\.(test|spec|e2e|eval|stories)\.[^.]+$|\.(test|spec)-d\.[cm]?[jt]sx?$|\.(cy|story)\.[cm]?[jt]sx?$|_tests?\.[^.]+$|_spec\.(?!(mdx?|markdown|rst|adoc|txt)$)[^.]+$|^test_.+\.py$|^tests\.(py|rs)$|\.tftest\.(hcl|json)$|^conftest\.py$|^(vitest|jest)\.setup\.[^.]+$|\.bats$|\.feature$|\.robot$|\.tests\.ps1$)"#
    let isCppTest =
      matches(#"\.(cc|cpp|cxx|mm|h|hpp)$"#, name, ignoringCase: true)
      && (matches(#"_unittests?\.[^.]+$"#, name, ignoringCase: true) || directories.contains("unittests")
        || (matches(#"Tests?\.(cc|cpp|cxx)$"#, name) && directories.contains { matches(#"^(ut|ft|unittests|localtests)_"#, $0) }))
    if matches(testName, name, ignoringCase: true) || matches(#"((Tests?|Spec)\.(java|kt|kts|scala|groovy|cs|php|swift|m)|Tests?\.mm)$"#, name)
      || matches(#"^(test|spec)\.([cm]?[jt]s|[jt]sx)$"#, name, ignoringCase: true)
      || within(["__tests__", "__test__", "cypress", "e2e", "evals", "spec", "specs", "test", "tests"])
      || segments.contains(where: { matches(#"\.([A-Z][A-Za-z0-9]*)?Tests?$"#, $0) })
      || matches(#"(^|/)src/[a-z]\w*Test/((assets|groovy|java|kotlin|res|resources|scala)/|AndroidManifest\.xml$)"#, path)
      || matches(#"[^/]Tests/.*\.(swift|mm?|h|plist)$"#, path) || isCppTest
    {
      return .tests
    }
    if matches(#"ContextModelSnapshot\.cs$|(^|/)meta/(\d{4,}_snapshot|_journal)\.json$|(^|/)\d{14}_[^/]+/snapshot\.json$"#, path) {
      return .generated
    }
    if (matches(#"^(readme|changelog|contributing|authors|contributors|license|licence|copying|notice)$|\.(md|mdx|markdown|rst|adoc|txt)$"#, name, ignoringCase: true)
      || matches(#"^(LICEN[SC]E|Licen[sc]e|COPYING)[-_][\w-]+(\.\d+)*$"#, name))
      && !matches(#"^(requirements.*|(dev|test)-requirements|constraints.*|CMakeLists|robots|llms)\.txt$"#, name, ignoringCase: true)
      && !matches(#"(^|/)requirements/[^/]+\.txt$"#, path, ignoringCase: true)
    {
      return .docs
    }
    return .code
  }

  /// Source, then tests, then generated files, each by path, with every directory kept together.
  static func reviewOrder<File>(_ files: [File], path: (File) -> String) -> [File] {
    let ranked = files.map { file -> (file: File, path: String, tier: Int) in
      let name = path(file)
      var tier = 2
      if name.range(of: #"(^|/)(__snapshots__|dist|build|vendor)/|\.snap$"#, options: .regularExpression) == nil {
        switch kind(of: name) {
        case .generated: tier = 2
        case .tests, .mocks: tier = 1
        case .code, .docs: tier = 0
        }
      }
      return (file, name, tier)
    }
    let sorted = ranked.sorted { $0.tier != $1.tier ? $0.tier < $1.tier : $0.path.localizedCompare($1.path) == .orderedAscending }

    func group(_ items: [(file: File, parts: [Substring])], _ depth: Int) -> [File] {
      var keys: [String] = []
      var groups: [String: [(file: File, parts: [Substring])]] = [:]
      for item in items {
        let key = String(item.parts[safe: depth] ?? "") + (item.parts.count > depth + 1 ? "/" : "")
        if groups[key] == nil { keys.append(key) }
        groups[key, default: []].append(item)
      }
      return keys.flatMap { key in key.hasSuffix("/") ? group(groups[key]!, depth + 1) : groups[key]!.map(\.file) }
    }
    return group(sorted.map { ($0.file, $0.path.split(separator: "/", omittingEmptySubsequences: false)) }, 0)
  }
}

/// Which parts of two versions of a line differ, and how a line breaks in a narrow view.
nonisolated enum LineText {
  /// The words that differ, as UTF-16 ranges in each. Empty when the lines have too little in common to compare.
  static func changedWords(_ old: String, _ new: String) -> (old: [Range<Int>], new: [Range<Int>]) {
    let a = words(old)
    let b = words(new)
    var head = 0
    while head < a.count, head < b.count, a[head].text == b[head].text { head += 1 }
    var tail = 0
    while tail < a.count - head, tail < b.count - head, a[a.count - 1 - tail].text == b[b.count - 1 - tail].text { tail += 1 }
    let n = a.count - head - tail
    let m = b.count - head - tail
    var keptA = [Bool](repeating: false, count: a.count)
    var keptB = [Bool](repeating: false, count: b.count)
    for i in 0..<head {
      keptA[i] = true
      keptB[i] = true
    }
    for i in 0..<tail {
      keptA[a.count - 1 - i] = true
      keptB[b.count - 1 - i] = true
    }
    // The longest common run of words, unless the lines are too long to be worth it.
    if n > 0, m > 0, n * m <= 200_000 {
      var table = [Int32](repeating: 0, count: (n + 1) * (m + 1))
      for i in stride(from: n - 1, through: 0, by: -1) {
        for j in stride(from: m - 1, through: 0, by: -1) {
          table[i * (m + 1) + j] =
            a[head + i].text == b[head + j].text
            ? table[(i + 1) * (m + 1) + j + 1] + 1 : max(table[(i + 1) * (m + 1) + j], table[i * (m + 1) + j + 1])
        }
      }
      var i = 0
      var j = 0
      while i < n, j < m {
        if a[head + i].text == b[head + j].text {
          keptA[head + i] = true
          keptB[head + j] = true
          i += 1
          j += 1
        } else if table[(i + 1) * (m + 1) + j] >= table[i * (m + 1) + j + 1] {
          i += 1
        } else {
          j += 1
        }
      }
    }

    let common = zip(a, keptA).reduce(0) { total, pair in total + (pair.1 && !pair.0.isSpace ? pair.0.range.count : 0) }
    let size = max(a.reduce(0) { $0 + ($1.isSpace ? 0 : $1.range.count) }, b.reduce(0) { $0 + ($1.isSpace ? 0 : $1.range.count) })
    guard common * 4 >= size else { return ([], []) }

    func changed(_ words: [Word], _ kept: [Bool]) -> [Range<Int>] {
      var ranges: [Range<Int>] = []
      var index = 0
      while index < words.count {
        defer { index += 1 }
        guard !kept[index] else { continue }
        var range = words[index].range
        // One space between two changed words is part of the change.
        if let last = ranges.last, range.lowerBound - last.upperBound <= 1, index > 0, words[index - 1].isSpace || last.upperBound == range.lowerBound {
          range = last.lowerBound..<range.upperBound
          ranges.removeLast()
        }
        ranges.append(range)
      }
      return ranges
    }
    return (changed(a, keptA), changed(b, keptB))
  }

  private struct Word {
    var text: ArraySlice<UInt16>
    var range: Range<Int>
    var isSpace: Bool
  }

  private static func words(_ line: String) -> [Word] {
    let units = Array(line.utf16)
    func group(_ unit: UInt16) -> Int {
      if unit == 0x20 || unit == 0x09 { return 1 }
      let isWord = (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) || unit == 0x5F || unit >= 0x80
      return isWord ? 2 : 0
    }
    var words: [Word] = []
    var start = 0
    for index in 0..<units.count {
      let kind = group(units[index])
      if kind != 0, index + 1 < units.count, group(units[index + 1]) == kind { continue }
      words.append(Word(text: units[start...index], range: start..<(index + 1), isSpace: kind == 1))
      start = index + 1
    }
    return words
  }

  static let tabWidth = 4

  /// Where a line breaks when `columns` characters fit, as UTF-16 ranges. Breaks after a space when one is near.
  static func wrap(_ line: String, columns: Int) -> [Range<Int>] {
    let count = line.utf16.count
    let columns = max(columns, 8)
    // Every unit takes at most two columns, except tabs.
    if count * 2 <= columns, !line.utf8.contains(9) { return [0..<count] }
    let units = Array(line.utf16)
    var rows: [Range<Int>] = []
    var start = 0
    var column = 0
    var lastBreak = 0
    var index = 0
    while index < units.count {
      let unit = units[index]
      let width = width(unit, at: column)
      if column + width > columns, index > start {
        // A space is worth breaking at while the row stays at least half full.
        let end = (lastBreak - start) * 2 >= columns ? lastBreak : index
        rows.append(start..<end)
        start = end
        index = end
        column = 0
        continue
      }
      column += width
      index += 1
      if unit == 0x20 || unit == 0x09 { lastBreak = index }
    }
    rows.append(start..<units.count)
    return rows
  }

  private static func width(_ unit: UInt16, at column: Int) -> Int {
    switch unit {
    case 0x09: tabWidth - column % tabWidth
    // Marks that sit on the character before them, and the second half of a pair.
    case 0x0300...0x036F, 0x200B...0x200F, 0xFE00...0xFE0F, 0xDC00...0xDFFF: 0
    case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xD800...0xDBFF, 0xF900...0xFAFF, 0xFF00...0xFF60, 0xFFE0...0xFFE6: 2
    default: 1
    }
  }
}
