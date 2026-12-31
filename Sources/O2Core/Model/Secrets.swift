import Foundation

/// T3's rules for secrets in a message (packages/client-runtime/src/secretRequest.ts).
package enum Secrets {
  package static let note = "Kept out of chat, in a private file this agent’s commands can read for 24 hours"
  package static let failed = "Could not secure all keys. Try again."

  package struct Found: Equatable {
    package var name: String
    package var value: String
    package var text = ""

    package init(name: String, value: String, text: String = "") { (self.name, self.value, self.text) = (name, value, text) }
  }

  private enum Body { case alphanumeric, letters }

  // Only known prefixes and lengths: catching an ordinary paste is worse than missing a key.
  // Group 1 is the prefix, group 2 the random part when something follows it.
  private static let shapes: [(name: String, pattern: NSRegularExpression, body: Body?)] = [
    ("OPENROUTER_API_KEY", "(sk-or-v1-)[0-9a-f]{64}", nil),
    ("ANTHROPIC_API_KEY", "(sk-ant-(?:api03|admin01)-)([A-Za-z0-9_-]{93})AA", .alphanumeric),
    ("CLAUDE_CODE_OAUTH_TOKEN", "(sk-ant-oat01-)[A-Za-z0-9_-]{80,120}", .alphanumeric),
    ("OPENAI_API_KEY", "(sk-(?:proj|svcacct|admin)-)(?:[A-Za-z0-9_-]{74}|[A-Za-z0-9_-]{58})T3BlbkFJ(?:[A-Za-z0-9_-]{74}|[A-Za-z0-9_-]{58})", .alphanumeric),
    ("OPENAI_API_KEY", "(sk-)[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}", .alphanumeric),
    ("GITHUB_TOKEN", "(gh[pousr]_)[A-Za-z0-9]{36}", .alphanumeric),
    ("GITHUB_TOKEN", "(github_pat_)[A-Za-z0-9]{22}_[A-Za-z0-9]{59}", .alphanumeric),
    ("GOOGLE_API_KEY", "(AIza)[0-9A-Za-z_-]{35}", .alphanumeric),
    ("GROQ_API_KEY", "(gsk_)[A-Za-z0-9]{52}", .alphanumeric),
    ("XAI_API_KEY", "(xai-)[A-Za-z0-9]{80}", .alphanumeric),
    ("HF_TOKEN", "(hf_)[A-Za-z]{34}", .letters),
    ("PERPLEXITY_API_KEY", "(pplx-)[A-Za-z0-9]{48}", .alphanumeric),
    ("REPLICATE_API_TOKEN", "(r8_)[A-Za-z0-9]{37}", .alphanumeric),
    ("STRIPE_SECRET_KEY", "((?:sk|rk)_(?:live|test)_)[A-Za-z0-9]{24,247}", .alphanumeric),
    ("NPM_TOKEN", "(npm_)[A-Za-z0-9]{36}", .alphanumeric),
    ("LINEAR_API_KEY", "(lin_api_)[A-Za-z0-9]{40}", .alphanumeric),
    ("SENDGRID_API_KEY", "(SG\\.)[A-Za-z0-9_-]{22}\\.[A-Za-z0-9_-]{43}", .alphanumeric),
    ("SLACK_TOKEN", "(xox[bp]-)[0-9]{6,}-[0-9]{6,}(?:-[0-9]{6,})?-[A-Za-z0-9]{24,64}", nil),
  ].map { ($0.0, pattern("^" + $0.1 + "$"), $0.2) }

  /// Build tools ship variables with these prefixes to the browser, so their value is public.
  private static let published = [
    "NEXT_PUBLIC_", "NUXT_PUBLIC_", "EXPO_PUBLIC_", "PUBLIC_", "VITE_", "REACT_APP_", "VUE_APP_", "GATSBY_", "STORYBOOK_",
  ]
  private static let assignment = pattern(
    #"^(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]{0,63})[ \t]*=[ \t]*(["']?)([^\s"'#]+)\2(?:[ \t]*#.*)?$"#)
  private static let name = pattern(#"^[A-Za-z_][A-Za-z0-9_]{0,63}$"#)
  private static let file = pattern(
    #"\b([A-Za-z_][A-Za-z0-9_]{0,63}) \(saved in `[^`\r\n]+[\\/]secrets[\\/]files[\\/][0-9a-f]{32}`; read it inside commands and never print it\)"#)

  private static func pattern(_ source: String) -> NSRegularExpression { try! NSRegularExpression(pattern: source) }

  private static func groups(_ regex: NSRegularExpression, _ text: String) -> [String]? {
    let value = text as NSString
    guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: value.length)) else { return nil }
    return (0..<match.numberOfRanges).map {
      match.range(at: $0).location == NSNotFound ? "" : value.substring(with: match.range(at: $0))
    }
  }

  // Random text has both cases, two capitals in a row and a digit; names in code almost never do.
  private static func looksRandom(_ text: String, _ body: Body) -> Bool {
    text.contains(/[a-z]/) && text.contains(/[A-Z]{2}/) && (body == .letters || text.contains(/[0-9]/))
  }

  private static func shapeName(_ value: String) -> String? {
    for shape in shapes {
      guard let found = groups(shape.pattern, value) else { continue }
      if let body = shape.body {
        let random = found.count > 2 ? found[2] : String(value.dropFirst(found[1].count))
        guard looksRandom(random, body) else { return nil }
      }
      return shape.name
    }
    return nil
  }

  /// The key when the whole text is one known shape, alone or as `NAME=value`.
  package static func detect(_ text: String) -> Found? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf16.count <= 512 else { return nil }
    let assigned = groups(assignment, trimmed)
    if let own = assigned?[1].uppercased(), published.contains(where: own.hasPrefix) { return nil }
    let value = assigned?[3] ?? trimmed
    guard let shape = shapeName(value) else { return nil }
    return Found(name: assigned?[1] ?? shape, value: value)
  }

  /// Takes the lines that are keys out of a paste. Nil when there are none.
  package static func detectAll(_ paste: String) -> (secrets: [Found], text: String)? {
    var secrets: [Found] = []
    var remaining = ""
    var rest = Substring(paste)
    while !rest.isEmpty {
      // "\r\n" is one character here.
      let end = rest.firstIndex(where: \.isNewline)
      let line = String(rest[..<(end ?? rest.endIndex)])
      if var found = detect(line) {
        found.text = line
        secrets.append(found)
      } else {
        remaining += line
        if let end { remaining.append(rest[end]) }
      }
      rest = end.map { rest[rest.index(after: $0)...] } ?? ""
    }
    guard !secrets.isEmpty else { return nil }
    return (secrets, remaining.allSatisfy(\.isWhitespace) ? "" : remaining)
  }

  package enum NameProblem { case invalid, taken }

  /// A name must work as an environment variable and must not itself look like a key.
  package static func problem(name value: String, taken: [String]) -> NameProblem? {
    if groups(name, value) == nil || detect(value) != nil { return .invalid }
    return taken.contains(value) ? .taken : nil
  }

  /// What the message holds in place of a stored key.
  package static func reference(_ name: String, file: String) -> String {
    "\(name) (saved in `\(file)`; read it inside commands and never print it)"
  }

  package struct Saved: Equatable {
    package var name: String
    /// The whole reference, which starts with the name.
    package var range: NSRange

    package init(name: String, range: NSRange) { (self.name, self.range) = (name, range) }
  }

  package static func saved(in text: String) -> [Saved] {
    guard text.contains("never print it)") else { return [] }
    let value = text as NSString
    return file.matches(in: text, range: NSRange(location: 0, length: value.length))
      .map { Saved(name: value.substring(with: $0.range(at: 1)), range: $0.range) }
  }

  /// The text with each reference as its name.
  package static func readable(_ text: String, after: String = "") -> String {
    let found = saved(in: text)
    guard !found.isEmpty else { return text }
    let value = NSMutableString(string: text)
    for item in found.reversed() { value.replaceCharacters(in: item.range, with: item.name + after) }
    return value as String
  }
}
