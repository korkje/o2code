import Foundation

/// Points at a thread on any T3 server, as T3 writes it in messages and on the clipboard.
public struct ThreadLink: Hashable, Sendable {
  public var environmentId: String
  public var threadId: String

  public init(environmentId: String, threadId: String) {
    self.environmentId = environmentId
    self.threadId = threadId
  }

  /// Reads `t3-thread://v1/…`, `t3-thread://v2/…` and `https://app.t3.codes/threads/…`.
  public init?(_ url: URL) {
    let text = url.absoluteString
    guard let start = ["t3-thread://v2/", "t3-thread://v1/", Self.hosted].first(where: text.hasPrefix) else { return nil }
    let parts = text.dropFirst(start.count).prefix { $0 != "?" && $0 != "#" }.split(separator: "/", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { return nil }
    // Version 2 holds the ids as they are; the others escape them.
    let ids = start.hasSuffix("v2/") ? parts : parts.compactMap(\.removingPercentEncoding)
    guard ids.count == 2 else { return nil }
    (environmentId, threadId) = (ids[0], ids[1])
  }

  private static let hosted = "https://app.t3.codes/threads/"

  /// Opens the thread in a browser, and in this app.
  public var url: URL {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.")
    let parts = [environmentId, threadId].map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }
    return URL(string: Self.hosted + parts.joined(separator: "/"))!
  }

  public func markdown(title: String) -> String {
    let label = title.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacing(/[\[\]\\*_`~<&|$]/) { "\\" + $0.output }
    return label.isEmpty ? url.absoluteString : "[\(label)](\(url.absoluteString))"
  }
}
