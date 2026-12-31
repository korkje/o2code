import Foundation

/// T3's rules for what is typed in an address field (packages/shared/src/preview.ts).
enum Address {
  enum Failure: Error, Equatable { case empty, parse, unsupported(String) }

  private static let nonWeb: Set = [
    "about:", "blob:", "chrome:", "data:", "file:", "ftp:", "javascript:", "mailto:", "sms:", "ssh:", "tel:", "view-source:", "ws:", "wss:",
  ]
  private static let localhostName = #"(?:[a-z\d](?:[a-z\d-]*[a-z\d])?\.)*localhost\.?"#
  private static let addressHost = "^(?:\(localhostName)|\\d{1,3}(?:\\.\\d{1,3}){3}|\\[[\\da-f:.]+\\])$"

  private static func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
  }

  private static func scheme(_ text: String) -> String? {
    text.prefixMatch(of: /([A-Za-z][A-Za-z\d+.\-]*):/).map { $0.1.lowercased() + ":" }
  }

  private static func hasAuthority(_ text: String) -> Bool { matches(text, #"^(?:[a-z][a-z\d+.-]*://|https?:/)"#) }
  private static func isHostAndPort(_ text: String) -> Bool { matches(text, #"^[^/?#:@]+:\d+(?:[/?#]|$)"#) }

  /// A web address as typed, completed with a scheme.
  static func normalize(_ raw: String) throws(Failure) -> String {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { throw .empty }
    let prefix = scheme(text)
    if let prefix, nonWeb.contains(prefix) { throw .unsupported(prefix) }
    let useHttp = matches(text, #"^(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\])(?::|/|$)"#)
    let isExplicit = hasAuthority(text) || ((prefix == "http:" || prefix == "https:") && !isHostAndPort(text))
    let candidate = isExplicit ? text : "\(useHttp ? "http" : "https")://\(text)"
    guard let url = WebURL(candidate) else {
      if let other = scheme(candidate), other != "http:", other != "https:" { throw .unsupported(other) }
      throw .parse
    }
    // Read again rather than swap the scheme, so an explicit :443 survives as a port of its own.
    if !isExplicit, !useHttp, Hosts.isThisMachine(url.hostname), let plain = WebURL("http://\(text)") { return plain.href }
    return url.href
  }

  /// What Return in the address field opens: the address, or a search for the text.
  static func resolve(_ input: String, search template: String = SearchEngine.duckduckgo.template) throws(Failure) -> String {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if hasAuthority(text) || text.isEmpty { return try normalize(text) }
    let isProtocolRelative = matches(text, #"^//[^/?#\\\s]"#)
    let address = isProtocolRelative ? String(text.dropFirst(2)) : text
    func search() -> String { SearchEngine.fill(template, with: text) }

    if address.contains(where: \.isWhitespace) {
      // A search, unless it starts with localhost, or an address and a port, then a path.
      if let match = address.prefixMatch(of: /([^\/?#:@]+|\[[^\/?#@]+\])(:\d+)?[\/?#]/),
        matches(String(match.1), match.2 == nil ? "^\(localhostName)$" : addressHost),
        let url = try? normalize(text)
      {
        return url
      }
      return search()
    }
    // Schemes are judged before an address is completed, or mailto would read as a name and password.
    if let prefix = scheme(text), nonWeb.contains(prefix) || !isHostAndPort(text) {
      if prefix == "http:" || prefix == "https:" { return try normalize(text) }
      if nonWeb.contains(prefix) { throw .unsupported(prefix) }
      // An unknown prefix such as "std::vector" or "re:invent" is text.
      return search()
    }
    if !isProtocolRelative, address.wholeMatch(of: /[^\s@:\/?#\\]+@(?:[^\s@:\/?#\\.]+\.)+\p{L}[^\s@:\/?#\\.]*\.?/) != nil,
      !(WebURL("https://\(address)").map { Hosts.isThisMachine($0.hostname) } ?? false)
    {
      return search()
    }
    let authority = address.split(maxSplits: 1, omittingEmptySubsequences: false) { "/?#".contains($0) }.first.map(String.init) ?? ""
    let hostAndPort = authority.replacing(/^[^@]*@/, with: "")
    let host = hostAndPort.replacing(/:\d+$/, with: "")
    if host.count < hostAndPort.count || matches(host, addressHost) || matches(host, #"^[^.]+(?:\.[^.]+)+\.?$"#),
      let url = try? normalize(text)
    {
      return url
    }
    return search()
  }
}

/// An http or https URL, read the way browsers read it. Foundation's reading differs in the host,
/// in backslashes and in the default port, and T3's rules depend on those.
struct WebURL: Equatable {
  var scheme: String
  var user: String
  var hostname: String
  var port: Int?
  var path: String
  var query: String?
  var fragment: String?

  var host: String { hostname + (port.map { ":\($0)" } ?? "") }
  var effectivePort: Int { port ?? (scheme == "https" ? 443 : 80) }
  var origin: String { "\(scheme)://\(host)" }
  var href: String {
    "\(scheme)://\(user.isEmpty ? "" : user + "@")\(host)\(path)\(query.map { "?" + $0 } ?? "")\(fragment.map { "#" + $0 } ?? "")"
  }

  init?(_ text: String) {
    var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines).filter { !"\t\n\r".contains($0) })
    guard let colon = rest.firstIndex(of: ":") else { return nil }
    scheme = rest[..<colon].lowercased()
    guard scheme == "http" || scheme == "https" else { return nil }
    rest = rest[rest.index(after: colon)...].drop { $0 == "/" || $0 == "\\" }
    let end = rest.firstIndex { "/\\?#".contains($0) } ?? rest.endIndex
    var authority = rest[..<end]
    rest = rest[end...]

    user = ""
    if let at = authority.lastIndex(of: "@") {
      let parts = authority[..<at].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
      let name = Self.escape(parts.first ?? "", keeping: Self.inUserInfo)
      let password = parts.count > 1 ? Self.escape(parts[1], keeping: Self.inUserInfo) : ""
      user = password.isEmpty ? name : "\(name):\(password)"
      authority = authority[authority.index(after: at)...]
    }
    var portText: Substring?
    if authority.hasPrefix("[") {
      guard let close = authority.firstIndex(of: "]") else { return nil }
      let after = authority[authority.index(after: close)...]
      if !after.isEmpty {
        guard after.hasPrefix(":") else { return nil }
        portText = after.dropFirst()
      }
      authority = authority[...close]
    } else if let split = authority.lastIndex(of: ":") {
      portText = authority[authority.index(after: split)...]
      authority = authority[..<split]
    }
    if let portText, !portText.isEmpty {
      guard portText.allSatisfy(\.isASCII), portText.allSatisfy(\.isNumber), let number = Int(portText), number < 65_536 else { return nil }
      port = number == (scheme == "https" ? 443 : 80) ? nil : number
    }
    guard let name = Self.host(String(authority)) else { return nil }
    hostname = name

    let hash = rest.firstIndex(of: "#")
    if let hash { fragment = Self.escape(rest[rest.index(after: hash)...], keeping: { !" \"<>`".unicodeScalars.contains($0) }) }
    var before = rest[..<(hash ?? rest.endIndex)]
    if let mark = before.firstIndex(of: "?") {
      query = Self.escape(before[before.index(after: mark)...], keeping: { !" \"<>#'".unicodeScalars.contains($0) })
      before = before[..<mark]
    }
    var segments: [String] = []
    let raw = before.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }.dropFirst()
    for (index, part) in raw.enumerated() {
      let isLast = index == raw.count - 1
      switch part.lowercased() {
      case ".", "%2e": if isLast { segments.append("") }
      case "..", ".%2e", "%2e.", "%2e%2e":
        if !segments.isEmpty { segments.removeLast() }
        if isLast { segments.append("") }
      default: segments.append(Self.escape(part, keeping: { !" \"#<>?`{}".unicodeScalars.contains($0) }))
      }
    }
    path = "/" + segments.joined(separator: "/")
  }

  private static func inUserInfo(_ character: Unicode.Scalar) -> Bool { !" \"#<>?`{}/:;=@[\\]^|".unicodeScalars.contains(character) }

  /// Percent-encodes controls, non-ASCII and what `keeping` refuses. What is encoded already stays.
  private static func escape(_ text: Substring, keeping: (Unicode.Scalar) -> Bool) -> String {
    var out = ""
    for scalar in text.unicodeScalars {
      if scalar.value > 0x20, scalar.value < 0x7F, keeping(scalar) {
        out.unicodeScalars.append(scalar)
      } else {
        for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
      }
    }
    return out
  }

  private static func host(_ text: String) -> String? {
    if text.hasPrefix("[") {
      var address = in6_addr()
      guard text.hasSuffix("]"), inet_pton(AF_INET6, String(text.dropFirst().dropLast()), &address) == 1 else { return nil }
      var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
      guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
      return "[" + String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) + "]"
    }
    guard var name = text.removingPercentEncoding?.lowercased(), !name.isEmpty else { return nil }
    let forbidden = " #%/:<>?@[\\]^|"
    guard !name.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F || forbidden.unicodeScalars.contains($0) }) else { return nil }
    if !name.allSatisfy(\.isASCII) {
      guard let encoded = URLComponents(string: "http://\(name)/")?.encodedHost, encoded.allSatisfy(\.isASCII) else { return nil }
      name = encoded.lowercased()
    }
    // A host that ends in a number is an IPv4 address in one of its forms, such as 127.1.
    let trimmed = name.hasSuffix(".") ? String(name.dropLast()) : name
    let last = trimmed.split(separator: ".", omittingEmptySubsequences: false).last ?? ""
    guard !last.isEmpty, last.allSatisfy(\.isNumber) || last.wholeMatch(of: /0x[0-9a-f]*/) != nil else { return name }
    var address = in_addr()
    guard inet_aton(trimmed, &address) == 1 else { return nil }
    let bytes = withUnsafeBytes(of: address.s_addr) { Array($0) }
    return bytes.map(String.init).joined(separator: ".")
  }
}

/// Which hosts are this machine or its own network (packages/shared/src/hostClassification.ts).
enum Hosts {
  static func plain(_ host: String) -> String {
    var name = host.lowercased()
    if name.hasPrefix("[") { name.removeFirst() }
    if name.hasSuffix("]") { name.removeLast() }
    while name.hasSuffix(".") { name.removeLast() }
    return name
  }

  private static func ipv4(_ host: String) -> [Int]? {
    let parts = plain(host).split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
    guard parts.count == 4, parts.allSatisfy({ $0.map { (0...255).contains($0) } == true }) else { return nil }
    return parts.compactMap { $0 }
  }

  static func isLoopback(_ host: String) -> Bool {
    let name = plain(host)
    return name == "localhost" || name == "::1" || ipv4(name)?.first == 127
  }

  /// Loopback, the wildcard addresses and *.localhost: what a browser reaches on its own machine.
  static func isThisMachine(_ host: String) -> Bool {
    let name = plain(host)
    return isLoopback(name) || name == "0.0.0.0" || name == "::" || name.hasSuffix(".localhost")
  }

  static func isPrivate(_ host: String) -> Bool {
    let name = plain(host)
    if isThisMachine(name) || name.hasSuffix(".local") || name.hasSuffix(".ts.net") || name == "home.arpa" || name.hasSuffix(".home.arpa") { return true }
    if !name.contains("."), !name.contains(":") { return true }
    if let parts = ipv4(name) {
      return [0, 10, 127].contains(parts[0]) || (parts[0] == 100 && (64...127).contains(parts[1]))
        || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 169 && parts[1] == 254)
    }
    return name.wholeMatch(of: /f[cd][0-9a-f]{2}:.*|fe[89ab][0-9a-f]:.*/) != nil
  }
}

/// Where the address field searches (T3's browserSearchEngine).
enum SearchEngine: String, CaseIterable, Identifiable {
  case duckduckgo, google, bing, brave, kagi, ecosia, custom

  var id: String { rawValue }

  var title: String {
    switch self {
    case .duckduckgo: "DuckDuckGo"
    case .google: "Google"
    case .bing: "Bing"
    case .brave: "Brave"
    case .kagi: "Kagi"
    case .ecosia: "Ecosia"
    case .custom: "Custom"
    }
  }

  var template: String {
    switch self {
    case .duckduckgo, .custom: "https://duckduckgo.com/?q=%s"
    case .google: "https://www.google.com/search?q=%s"
    case .bing: "https://www.bing.com/search?q=%s"
    case .brave: "https://search.brave.com/search?q=%s"
    case .kagi: "https://kagi.com/search?q=%s"
    case .ecosia: "https://www.ecosia.org/search?q=%s"
    }
  }

  /// A custom address with `%s` in its path or query. Anything else searches with DuckDuckGo.
  func template(custom: String) -> String {
    let text = custom.trimmingCharacters(in: .whitespacesAndNewlines)
    return self == .custom && Self.isValid(text) ? text : template
  }

  static func isValid(_ template: String) -> Bool {
    // Two queries land on different hosts only when `%s` sits before the path.
    guard template.contains("%s"), let one = WebURL(fill(template, with: "a")), let other = WebURL(fill(template, with: "b")) else { return false }
    return one.user == other.user && one.host == other.host
  }

  /// As JavaScript's encodeURIComponent.
  static func fill(_ template: String, with query: String) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
    return template.replacing("%s", with: query.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
  }
}
