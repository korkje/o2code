import Foundation

/// Links that name files, as agents write them (T3's packages/shared/src/fileLinks.ts and markdownLinks.ts).
nonisolated enum FileLink {
  struct Target: Equatable, Sendable {
    var path: String
    var line: Int?
    var endLine: Int?
  }

  /// Takes `:12`, `:12:4`, `:12-20` or a `#L12-L20` anchor off a path.
  static func split(_ path: String, hash: String = "") -> Target {
    var target = Target(path: path)
    var line: Int?
    var end: Int?
    if let match = path.firstMatch(of: /:(\d+)(?::\d+|-(\d+))?$/) {
      line = Int(match.1)
      end = match.2.flatMap { Int($0) }
      target.path = String(path[..<match.range.lowerBound])
    } else if let match = hash.wholeMatch(of: /#[Ll](\d+)(?:[Cc]\d+)?(?:-[Ll]?(\d+)(?:[Cc]\d+)?)?/) {
      line = Int(match.1)
      end = match.2.flatMap { Int($0) }
    }
    guard let line, line > 0 else { return target }
    target.line = line
    if let end, end > line { target.endLine = end }
    return target
  }

  /// Folds `.` and `..` away, leaving those that climb above the start.
  static func normalize(_ path: String) -> String {
    var parts: [Substring] = []
    for part in path.split(separator: "/") {
      if part == "." { continue }
      if part == "..", let last = parts.last, last != ".." { parts.removeLast() } else { parts.append(part) }
    }
    let joined = parts.joined(separator: "/")
    return path.hasPrefix("/") ? "/" + joined : joined
  }

  private static let extensionless: Set = [
    "Makefile", "makefile", "GNUmakefile", "Dockerfile", "Containerfile", "Justfile", "justfile", "Rakefile", "Gemfile", "Procfile", "Brewfile",
    "Caddyfile", "Vagrantfile", "Jenkinsfile", "Podfile", "Fastfile", "Appfile", "Pipfile", "Tiltfile", "Earthfile", "Snakefile", "Dangerfile",
    "Guardfile", "Capfile", "Cartfile", "Berksfile", "BUILD", "WORKSPACE", "LICENSE", "LICENCE", "COPYING", "NOTICE", "AUTHORS", "CONTRIBUTORS",
    "CHANGELOG", "README", "CODEOWNERS",
  ]

  private static let roots = [
    "Users", "home", "tmp", "var", "etc", "opt", "mnt", "Volumes", "private", "root", "usr", "bin", "sbin", "lib", "lib64", "srv", "dev", "proc",
    "sys", "run", "boot", "media", "workspace", "workspaces",
  ]

  private static let topDomains: Set = [
    "com", "net", "org", "io", "dev", "app", "ai", "co", "edu", "gov", "mil", "info", "biz", "xyz", "me", "tv", "gg", "chat", "cloud", "site",
    "online", "tech", "store", "link",
  ]

  private static func isFileName(_ name: Substring) -> Bool {
    extensionless.contains(String(name)) || name.firstMatch(of: /\.[A-Za-z0-9_-]+$/) != nil
  }

  private static func looksLikeHost(_ segment: Substring) -> Bool {
    if segment.hasPrefix(".") { return false }
    if segment == "localhost" || segment.wholeMatch(of: /\d+(\.\d+)+/) != nil { return true }
    let labels = segment.lowercased().split(separator: ".")
    return labels.count > 1 && topDomains.contains(String(labels.last!))
  }

  /// The file a link names, or nil when it names something else. The path is relative to `folder`
  /// when it lies inside it, else absolute.
  static func parse(_ href: String, folder: String) -> Target? {
    var text = href.trimmingCharacters(in: .whitespacesAndNewlines)
    var isFileURL = false
    if text.lowercased().hasPrefix("file:") {
      guard let url = URL(string: text) else { return nil }
      isFileURL = true
      text = url.path(percentEncoded: true) + (url.fragment.map { "#\($0)" } ?? "")
    } else if let match = text.firstMatch(of: /^([A-Za-z][A-Za-z0-9+.-]*):(.*)$/) {
      // `README.md:12` reads as a scheme to a URL parser.
      let name = match.1
      guard match.2.wholeMatch(of: /\d+(?::\d+|-\d+)?/) != nil, name.contains(".") || extensionless.contains(String(name)) else { return nil }
    }
    var hash = ""
    if let at = text.firstIndex(of: "#") {
      hash = String(text[at...])
      text = String(text[..<at])
    }
    if !isFileURL, let query = text.firstIndex(of: "?") { text = String(text[..<query]) }
    var target = split(text.removingPercentEncoding ?? text, hash: hash)
    let path = target.path
    guard !path.isEmpty, !path.hasPrefix("//") else { return nil }

    let isDotRelative = path.hasPrefix("./") || path.hasPrefix("../") || path.hasPrefix("~/")
    if !isFileURL, !isDotRelative {
      let parts = path.split(separator: "/")
      guard let last = parts.last else { return nil }
      if path.hasPrefix("/") {
        let isRooted = parts.count > 1 && roots.contains(String(parts[0]))
        guard isRooted || path.hasPrefix(folder + "/") || isFileName(last) || target.line != nil else { return nil }
      } else {
        guard !looksLikeHost(parts[0]) || (parts.count == 1 && target.line != nil && isFileName(last) && !topDomains.contains(String(last.split(separator: ".").last ?? ""))) else {
          return nil
        }
        guard parts.count > 1 || isFileName(last) || target.line != nil else { return nil }
      }
    }

    var full = path
    if path.hasPrefix("~/") {
      // The home folder of the server's machine, told by where the project lies.
      guard let home = folder.firstMatch(of: /^\/(Users|home)\/[^\/]+/) else { return nil }
      full = String(home.0) + path.dropFirst()
    } else if !path.hasPrefix("/") {
      full = folder + "/" + path
    }
    full = normalize(full)
    let root = normalize(folder)
    target.path = full.hasPrefix(root + "/") ? String(full.dropFirst(root.count + 1)) : full == root ? "" : full
    return target
  }
}
