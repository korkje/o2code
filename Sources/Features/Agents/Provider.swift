import Foundation
import T3Kit

/// A provider as its machine reports it. Values a newer server adds stay as their strings.
struct Provider: Identifiable, Equatable {
  let json: JSON
  init(_ json: JSON) { self.json = json }

  var id: String { text("instanceId") ?? "" }
  var driver: String { text("driver") ?? "" }
  var displayName: String? { text("displayName") }
  var badge: String? { text("badgeLabel") }
  var enabled: Bool { json["enabled"]?.bool ?? false }
  var installed: Bool { json["installed"]?.bool ?? false }
  var version: String? { text("version") }
  var installedVersion: String? { text("installedVersion") }
  /// `ready`, `warning`, `error` or `disabled`.
  var status: String { text("status") ?? "warning" }
  var message: String? { text("message") }
  var isAvailable: Bool { text("availability") != "unavailable" }
  var unavailableReason: String? { text("unavailableReason") }

  /// `authenticated`, `unauthenticated` or `unknown`.
  var authStatus: String { json["auth"]?["status"]?.string ?? "unknown" }
  var authType: String? { json["auth"]?["type"]?.string }
  var authLabel: String? { json["auth"]?["label"]?.string }
  var authEmail: String? { json["auth"]?["email"]?.string }
  var canLogout: Bool { json["auth"]?["canLogout"]?.bool == true }
  var canAuthenticate: Bool { json["setup"]?["canAuthenticate"]?.bool == true }
  var canInstall: Bool { json["setup"]?["canInstall"]?.bool == true }
  var documentationURL: URL? { WebAddress.url(json["setup"]?["documentationUrl"]?.string) }

  var models: [ProviderModel] { (json["models"]?.array ?? []).compactMap(ProviderModel.init) }
  var skills: [JSON] { json["skills"]?.array ?? [] }
  var mcpFailures: [JSON] { json["mcpStartupFailures"]?.array ?? [] }

  var compatibility: JSON? { json["compatibilityAdvisory"] }
  var compatibilityStatus: String? { compatibility?["status"]?.string }
  var versionAdvisory: JSON? { json["versionAdvisory"] }
  var updateState: JSON? { json["updateState"] }
  var updateStatus: String? { updateState?["status"]?.string }
  var updateRequired: [(name: String, version: String)] {
    (json["updateRequiredModels"]?.array ?? []).compactMap { model in
      guard let name = model["name"]?.string, let version = model["minVersion"]?.string else { return nil }
      return (name, version)
    }
  }

  private func text(_ key: String) -> String? { json[key]?.string.flatMap { $0.isEmpty ? nil : $0 } }
}

struct ProviderModel: Identifiable, Equatable {
  var slug: String
  var name: String
  var isCustom = false
  var isDefault = false
  var isLegacy = false
  var subProvider: String?
  var options: [JSON] = []
  var id: String { slug }

  init(slug: String, name: String? = nil, isCustom: Bool = false) {
    self.slug = slug
    self.name = name ?? slug
    self.isCustom = isCustom
  }

  init?(_ json: JSON) {
    guard let slug = json["slug"]?.string else { return nil }
    self.slug = slug
    name = json["name"]?.string ?? slug
    isCustom = json["isCustom"]?.bool == true
    isDefault = json["isDefault"]?.bool == true
    isLegacy = json["isLegacy"]?.bool == true
    subProvider = json["subProvider"]?.string
    options = json["capabilities"]?["optionDescriptors"]?.array ?? []
  }

  /// What the model can be told to do, in a few words.
  var capabilities: [String] {
    var labels: [String] = []
    for option in options {
      let id = option["id"]?.string
      if id == "fastMode" || (id == "serviceTier" && (option["options"]?.array ?? []).contains { $0["id"]?.string == "fast" }) {
        labels.append("Fast mode")
      } else if let label = option["label"]?.string {
        labels.append(label)
      }
    }
    let reasons = options.contains { ["reasoningEffort", "effort", "reasoning", "thinking", "variant"].contains($0["id"]?.string ?? "") }
    if !options.isEmpty, !reasons { labels.append("No reasoning") }
    return labels
  }
}

enum WebAddress {
  /// Only web pages are ever opened: a server's text must not start another app.
  static func url(_ text: String?) -> URL? {
    guard let text, let url = URL(string: text), url.scheme == "https" || url.scheme == "http", url.host()?.isEmpty == false
    else { return nil }
    return url
  }
}
