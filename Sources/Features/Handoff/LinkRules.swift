import Foundation
import O2Core
import T3Kit

/// What agents on one machine may do on a machine it links to (T3's `AuthMcpClientAccess`).
struct LinkAccess: Hashable {
  var value: String
  init(_ value: String) { self.value = value }
  init(_ mode: RuntimeMode) { value = mode.rawValue }

  static let choices = [LinkAccess("read-only")] + RuntimeMode.allCases.map { LinkAccess($0) }

  var name: String {
    if value == "read-only" { return "Read Only" }
    return RuntimeMode(rawValue: value)?.access.name ?? value
  }

  var detail: String {
    if value == "read-only" { return "Read projects and threads. Cannot start, message or change anything." }
    return RuntimeMode(rawValue: value)?.access.detail ?? ""
  }

  /// T3's words for what no level allows.
  static let limits =
    "An agent never gets more access there than its own mode here. Below full access, it can change only threads this link started, not that machine’s own threads, projects or settings."
}

/// A link from a machine to another one, as `peerLinks.list` gives it.
struct PeerLink: Identifiable, Equatable {
  var environmentId: String
  var label: String
  var urls: [String]
  var access: LinkAccess
  var expiresAt: Date?
  var lastError: String?
  var status: String
  var id: String { environmentId }

  init?(_ json: JSON) {
    guard let id = json["environmentId"]?.string else { return nil }
    environmentId = id
    label = json["label"]?.string ?? "Another machine"
    urls = (json["urls"]?.array ?? []).compactMap(\.string)
    access = LinkAccess(json["access"]?.string ?? "")
    expiresAt = json["expiresAt"]?.date
    lastError = json["lastError"]?.string
    status = json["status"]?.string ?? ""
  }

  /// T3 warns when a link ends within this many days.
  static let warningDays = 5

  enum Health: Equatable {
    case reachable(expiresInDays: Int?)
    case unreachable(String?)
    /// The machine answers, but the last call over the link failed.
    case failing(String)
    case expired
  }

  /// T3's `peerLinkHealth`.
  func health(now: Date) -> Health {
    if status == "expired" || expiresAt.map({ $0 <= now }) == true { return .expired }
    if status == "unreachable" { return .unreachable(lastError) }
    if let lastError { return .failing(lastError) }
    let days = expiresAt.map { Int(($0.timeIntervalSince(now) / 86_400).rounded(.up)) }
    return .reachable(expiresInDays: days.flatMap { $0 <= Self.warningDays ? $0 : nil })
  }
}

extension PeerLink.Health {
  var text: String {
    switch self {
    case .expired: "Expired. Link it again with a new pairing code."
    case .unreachable(let detail): detail ?? "Not answering right now."
    case .failing(let detail): detail
    case .reachable(let days):
      days.map { "Expires in \($0) \($0 == 1 ? "day" : "days"). Link it again to renew." } ?? "Reachable"
    }
  }
}

enum LinkPolicy {
  /// Why a managed policy turns links off on a machine, in T3's words. Nil when it does not.
  static func denial(_ policy: JSON?) -> String? {
    guard policy?["limits"]?["linkedEnvironments"]?.bool == false else { return nil }
    return "\(policy?["organization"]?.string ?? "Your organization")'s policy does not allow linked environments."
  }
}
