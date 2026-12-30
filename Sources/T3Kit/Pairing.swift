import Foundation

/// Where a T3 server lives.
public struct ServerAddress: Sendable, Codable, Hashable {
  public var base: URL
  public init(base: URL) { self.base = base }

  /// `orchestrationProtocol=2` is required: the server refuses the upgrade without it.
  var socket: URL {
    var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
    parts.scheme = parts.scheme == "https" ? "wss" : "ws"
    parts.path = "/ws"
    parts.queryItems = [
      URLQueryItem(name: "orchestrationProtocol", value: "2"),
      URLQueryItem(name: "clientSurface", value: "desktop"),
      URLQueryItem(name: "clientOs", value: "macOS"),
    ]
    return parts.url!
  }
}

/// A paired server: the address and the token that signs this Mac in.
public struct Session: Sendable, Codable, Hashable {
  public var server: ServerAddress
  public var token: String
  public var expiresAt: Date
}

public enum PairingError: LocalizedError {
  case notALink
  case refused(Int, String)

  public var errorDescription: String? {
    switch self {
    case .notALink: "That isn’t a T3 pairing link. It should look like http://127.0.0.1:3773/pair#token=…"
    case .refused(400...403, _): "The server didn’t accept this link. Links work once and expire after a few minutes, so create a new one."
    case .refused(let status, let body): "The server answered with an error (\(status)). \(body.prefix(200))"
    }
  }
}

public enum Pairing {
  /// Reads `http://host:port/pair#token=…`, or a hosted link that names the server in `host`.
  public static func parse(_ text: String) -> (server: ServerAddress, credential: String)? {
    guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      let scheme = parts.scheme?.lowercased(), parts.host != nil
    else { return nil }
    if scheme == "t3code", let inner = parts.queryItems?.first(where: { $0.name == "pairingUrl" })?.value { return parse(inner) }
    guard scheme == "http" || scheme == "https" else { return nil }
    let fragment = URLComponents(string: "?\(parts.percentEncodedFragment ?? "")")?.queryItems ?? []
    let items = fragment + (parts.queryItems ?? [])
    guard let credential = items.first(where: { $0.name == "token" })?.value, !credential.isEmpty else { return nil }
    if let host = items.first(where: { $0.name == "host" })?.value, let url = URL(string: host), url.host != nil {
      return (ServerAddress(base: url), credential)
    }
    parts.path = ""
    parts.fragment = nil
    parts.query = nil
    return parts.url.map { (ServerAddress(base: $0), credential) }
  }

  /// Trades the one-time credential for a session token (OAuth token exchange, RFC 8693).
  public static func pair(link: String, clientName: String) async throws -> Session {
    guard let (server, credential) = parse(link) else { throw PairingError.notALink }
    var form = URLComponents()
    form.queryItems = [
      "grant_type": "urn:ietf:params:oauth:grant-type:token-exchange",
      "subject_token": credential,
      "subject_token_type": "urn:t3:params:oauth:token-type:environment-bootstrap",
      "requested_token_type": "urn:ietf:params:oauth:token-type:access_token",
      "client_label": clientName,
      "client_device_type": "desktop",
      "client_os": "macOS",
    ].map { URLQueryItem(name: $0.key, value: $0.value) }

    var request = URLRequest(url: server.base.appending(path: "oauth/token"))
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(form.percentEncodedQuery!.replacing("+", with: "%2B").utf8)
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200, let reply = try? JSON.parse(data), let token = reply["access_token"]?.string else {
      throw PairingError.refused(status, String(decoding: data, as: UTF8.self))
    }
    return Session(
      server: server, token: token,
      expiresAt: Date().addingTimeInterval(reply["expires_in"]?.number ?? 30 * 86_400))
  }
}
