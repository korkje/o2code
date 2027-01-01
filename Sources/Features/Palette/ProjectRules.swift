import Foundation
import T3Kit

/// T3's rules for adding a project (client-runtime's operations/projects.ts and state/projects.ts).
enum Paths {
  static func separator(_ path: String) -> Character {
    path.hasPrefix("/") || path.hasPrefix("~/") ? "/" : path.contains("\\") ? "\\" : "/"
  }

  private static func isSeparator(_ character: Character?, in path: String) -> Bool {
    character == "/" || (character == "\\" && separator(path) == "\\")
  }

  static func endsInSeparator(_ path: String) -> Bool { isSeparator(path.last, in: path) }

  /// The folder being listed: all up to the last separator.
  static func directory(_ path: String) -> String {
    guard !endsInSeparator(path), let last = path.lastIndex(where: { isSeparator($0, in: path) }) else { return path }
    return String(path[...last])
  }

  /// What is being typed after it, which filters the list.
  static func leaf(_ path: String) -> String {
    guard let last = path.lastIndex(where: { isSeparator($0, in: path) }) else { return path }
    return String(path[path.index(after: last)...])
  }

  static func append(_ path: String, _ folder: String) -> String { directory(path) + folder + String(separator(path)) }

  /// Without separators at the end, which a root keeps.
  static func trimmed(_ path: String) -> String {
    var path = path.trimmingCharacters(in: .whitespacesAndNewlines)
    while path.count > 1, endsInSeparator(path), path != "~/", !(path.count == 3 && path.dropFirst().first == ":") { path.removeLast() }
    return path
  }

  /// The folder above, or nil at a root.
  static func parent(_ path: String) -> String? {
    let path = trimmed(path)
    if path == "/" || path == "~/" || path == "~" { return nil }
    guard let last = path.lastIndex(where: { isSeparator($0, in: path) }) else { return nil }
    return String(path[...last])
  }

  /// A typed path with its `.` and `..` worked out. `~/..` is the server's to resolve.
  static func resolved(_ path: String) -> String {
    let path = trimmed(path)
    let separator = separator(path)
    let parts = path.split(separator: separator, omittingEmptySubsequences: true).map(String.init)
    guard parts.contains(where: { $0 == "." || $0 == ".." }) else { return path }
    let root = path.hasPrefix("~/") ? "~/" : path.hasPrefix("/") ? "/" : parts.first.map { $0.hasSuffix(":") ? $0 + String(separator) : "" } ?? ""
    var out: [String] = []
    for part in parts.dropFirst(root == "~/" || root.hasSuffix(":" + String(separator)) ? 1 : 0) {
      if part == "." { continue }
      if part != ".." {
        out.append(part)
      } else if root == "~/", out.last == nil || out.last == ".." {
        out.append(part)
      } else {
        _ = out.popLast()
      }
    }
    return trimmed(root + out.joined(separator: String(separator)))
  }

  /// A project is named after its folder.
  static func title(_ path: String) -> String {
    let path = trimmed(path)
    return path.split(whereSeparator: { isSeparator($0, in: path) }).last.map(String.init) ?? path
  }

  /// Where the folder list starts: the chosen base folder, with a bare name meaning one under home.
  static func initial(_ base: String?) -> String {
    let base = base?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if base.isEmpty { return "~/" }
    let isAnchored = base == "~" || base.hasPrefix("/") || base.hasPrefix("~/") || base.hasPrefix("./") || base.hasPrefix("../")
      || base.dropFirst().hasPrefix(":")
    let path = isAnchored ? base : "~/" + base
    return endsInSeparator(path) ? path : path + String(separator(path))
  }

  /// Paths that name the same folder. Windows drives ignore case and take either slash.
  static func same(_ a: String, _ b: String) -> Bool {
    let key = { (path: String) in
      let path = trimmed(path)
      return path.dropFirst().hasPrefix(":") || path.hasPrefix("\\\\") ? trimmed(path.replacing("/", with: "\\")).lowercased() : path
    }
    return !trimmed(a).isEmpty && key(a) == key(b)
  }

  /// The subfolders to show while `leaf` is typed. Hidden ones wait for a dot.
  static func visible(_ names: [String], leaf: String) -> [String] {
    let shown = names.filter { leaf.hasPrefix(".") || !$0.hasPrefix(".") }
    guard !leaf.isEmpty else { return shown }
    let ranking = Ranking(leaf)
    return shown.compactMap { name in ranking.score(name).map { (name, $0) } }.sorted { $0.1 > $1.1 }.map(\.0)
  }
}

/// Where to clone from, and into which folder.
enum Clone {
  /// `owner/name` is on GitHub, and the address of a repository's page is the repository's.
  static func url(_ input: String) -> String {
    let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if input.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9\-]{0,38}\/[A-Za-z0-9._\-]+/) != nil {
      return "https://github.com/\(input.hasSuffix(".git") ? input : input + ".git")"
    }
    guard var parts = URLComponents(string: input), let scheme = parts.scheme, ["http", "https"].contains(scheme), let host = parts.host else { return input }
    let path = parts.path.split(separator: "/").map(String.init)
    let keep: Int? = switch host {
    case "github.com" where path.count > 2 && ["tree", "blob", "pull", "pulls", "issues", "commit", "commits", "releases", "actions", "wiki", "compare"].contains(path[2]): 2
    case "bitbucket.org" where path.count > 2: 2
    default: path.firstIndex(of: "-").flatMap { $0 >= 2 && path.first != "groups" ? $0 : nil }
    }
    guard let keep else { return input }
    parts.path = "/" + path.prefix(keep).joined(separator: "/")
    (parts.query, parts.fragment) = (nil, nil)
    return parts.string ?? input
  }

  /// The repository's own name, or empty where the address names none.
  static func name(_ address: String) -> String {
    var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
    let scheme = text.range(of: "://")
    if scheme != nil { text = String(text.prefix { $0 != "?" && $0 != "#" }) }
    let hasHost = (scheme != nil && !text.lowercased().hasPrefix("file:///")) || text.prefixMatch(of: /[^\/\\:]+@[^\/\\:]+:/) != nil
    if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
    let parts = text.split(whereSeparator: { "/\\:".contains($0) }).map(String.init)
    guard var name = parts.last?.trimmingCharacters(in: .whitespaces), !(hasHost && parts.count < 2),
      !(hasHost && parts.count == 2 && name.allSatisfy(\.isNumber))
    else { return "" }
    if name.hasSuffix(".git") { name.removeLast(4) }
    return name == "." || name == ".." ? "" : name
  }

  /// The folder a clone gets below its base: `repo`, or `host/owner/repo` like ghq.
  static func folder(_ url: String, ghq: Bool, repository: String? = nil) -> String {
    // `host:path` is SSH too, but a single letter before the colon is a Windows drive.
    let isShort = url.prefixMatch(of: /[^\/\\:]{2,}:/) != nil
    let address = url.contains("://") ? url : isShort ? "ssh://" + url.replacing(":", with: "/", maxReplacements: 1) : ""
    // Only a web address has a part after `#`; elsewhere it belongs to the name.
    if ghq, let parts = URLComponents(string: address.hasPrefix("http") ? address : address.replacing("#", with: "%23")), let host = parts.host, !host.isEmpty {
      var path = parts.path.split(separator: "/").map(String.init)
      if let last = path.last, last.hasSuffix(".git") { path[path.count - 1] = String(last.dropLast(4)) }
      if !path.isEmpty, !path.contains("..") { return ([host] + path).joined(separator: "/") }
    }
    return name(repository ?? url)
  }

  static func destination(_ directory: String, _ folder: String) -> String {
    guard !folder.isEmpty else { return directory }
    let base = Paths.endsInSeparator(directory) ? directory : directory + String(Paths.separator(directory))
    return base + folder
  }

  /// Walking into a folder keeps the clone's own folder at the end, unless that is the folder walked into.
  static func entering(_ folder: String, from path: String, leaf: String) -> String {
    let entered = Paths.append(path, folder)
    return folder.caseInsensitiveCompare(leaf) == .orderedSame ? entered : destination(entered, leaf)
  }
}

/// A host T3 can clone from, as its discovery reports it.
struct CloneSource: Equatable {
  /// "url", or the host's kind.
  let kind: String
  var title: String
  var hint = "URL"
  var isReady = true
  var problem: String?

  static let url = CloneSource(kind: "url", title: "Git URL")

  private static let known: [String: (title: String, hint: String)] = [
    "github": ("GitHub", "owner/repo"), "gitlab": ("GitLab", "group/project"), "bitbucket": ("Bitbucket", "workspace/repository"),
    "azure-devops": ("Azure DevOps", "project/repository"), "forgejo": ("Forgejo", "owner/repo"), "gitea": ("Gitea", "owner/repo"),
  ]

  /// The URL first, then the hosts the machine offers: those that are ready, by name. Only GitHub
  /// is offered until someone turns others on.
  static func list(discovery: JSON, offered: JSON?) -> [CloneSource] {
    let hosts: [CloneSource] = (discovery["sourceControlProviders"]?.array ?? []).compactMap { provider in
      guard let kind = provider["kind"]?.string, offered?[kind]?.bool ?? (kind == "github") else { return nil }
      let label = provider["label"]?.string ?? kind
      var source = CloneSource(kind: kind, title: known[kind]?.title ?? label, hint: known[kind]?.hint ?? "owner/repo")
      if provider["status"]?.string != "available" {
        (source.isReady, source.problem) = (false, provider["installHint"]?.string)
      } else if provider["auth"]?["status"]?.string == "unauthenticated" {
        (source.isReady, source.problem) = (false, provider["auth"]?["detail"]?["value"]?.string ?? "\(label) is not signed in.")
      }
      return source
    }
    return [url] + hosts.sorted { ($0.isReady ? 0 : 1, $0.title) < ($1.isReady ? 0 : 1, $1.title) }
  }
}
