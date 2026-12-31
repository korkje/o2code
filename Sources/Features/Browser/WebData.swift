import CryptoKit
import Foundation
import O2Core
import WebKit

/// What websites keep: apart from Safari's, one set for each machine, since localhost on two
/// machines is not the same site. A test run keeps nothing.
enum WebData {
  enum Part { case cookies, cache, all }

  private static var transient: [String: WKWebsiteDataStore] = [:]

  static func store(for server: Server?) -> WKWebsiteDataStore {
    let machine = server.map { $0.isThisMac ? "local" : $0.environmentId ?? $0.id } ?? "local"
    if AppModel.isStudio {
      let store = transient[machine] ?? .nonPersistent()
      transient[machine] = store
      return store
    }
    var bytes = Array(SHA256.hash(data: Data("o2code.browser.\(machine)".utf8)).prefix(16))
    bytes[6] = bytes[6] & 0x0F | 0x80
    bytes[8] = bytes[8] & 0x3F | 0x80
    let id = bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    return WKWebsiteDataStore(forIdentifier: id)
  }

  static func clear(_ part: Part) async {
    let cache: Set = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeOfflineWebApplicationCache]
    let types = switch part {
    case .cache: cache
    case .cookies: WKWebsiteDataStore.allWebsiteDataTypes().subtracting(cache)
    case .all: WKWebsiteDataStore.allWebsiteDataTypes()
    }
    var stores = Array(transient.values)
    if !AppModel.isStudio {
      for id in await WKWebsiteDataStore.allDataStoreIdentifiers { stores.append(WKWebsiteDataStore(forIdentifier: id)) }
    }
    for store in stores { await store.removeData(ofTypes: types, modifiedSince: .distantPast) }
    if part != .cache { Certificates.forget() }
  }
}

/// Certificates the person chose to trust although macOS does not.
enum Certificates {
  private static let key = "browser.certificates"
  private static var trusted = Set(AppModel.isStudio ? [] : UserDefaults.standard.stringArray(forKey: key) ?? [])

  /// What the page about a bad certificate shows of it.
  struct Info: Equatable {
    var name: String
    var issuer: String
    var fingerprint: String
  }

  static func info(_ trust: SecTrust) -> Info? {
    guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
    let name = { (certificate: SecCertificate) in SecCertificateCopySubjectSummary(certificate) as String? ?? "Unknown" }
    let fingerprint = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02X", $0) }.joined(separator: ":")
    return Info(name: name(leaf), issuer: name(chain.count > 1 ? chain[1] : leaf), fingerprint: fingerprint)
  }

  static func isTrusted(_ trust: SecTrust, at origin: String) -> Bool {
    info(trust).map { trusted.contains("\(origin) \($0.fingerprint)") } ?? false
  }

  static func remember(_ info: Info, at origin: String) {
    trusted.insert("\(origin) \(info.fingerprint)")
    if !AppModel.isStudio { UserDefaults.standard.set(Array(trusted), forKey: key) }
  }

  static func forget() {
    trusted = []
    if !AppModel.isStudio { UserDefaults.standard.removeObject(forKey: key) }
  }
}
