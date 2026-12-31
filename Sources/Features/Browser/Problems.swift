import Foundation

/// Why a page isn't shown.
struct PageFailure: Equatable {
  enum Kind: Equatable {
    case unreachable(String)
    case certificate(Certificates.Info, String)
    case crashed
    /// Another machine's localhost that could not be brought here. `direct` is its own address,
    /// when that is one this Mac may reach.
    case notCarried(String, direct: String?)
  }

  var url: String
  var kind: Kind

  /// T3's words for what went wrong (PreviewUnreachable). Nil for what is no failure: a load that
  /// was replaced, or one that turned into a download.
  static func message(for error: NSError) -> String? {
    if error.domain == NSURLErrorDomain {
      switch error.code {
      case NSURLErrorCancelled: return nil
      case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "DNS address could not be found"
      case NSURLErrorCannotConnectToHost: return "Connection refused"
      case NSURLErrorNetworkConnectionLost: return "Connection was closed"
      case NSURLErrorTimedOut: return "Connection timed out"
      case NSURLErrorNotConnectedToInternet: return "No internet connection"
      case NSURLErrorHTTPTooManyRedirects: return "Too many redirects"
      case NSURLErrorSecureConnectionFailed: return "A secure connection could not be made"
      case NSURLErrorAppTransportSecurityRequiresSecureConnection:
        return "This address is not encrypted, and o2code doesn’t open such pages from here"
      default: break
      }
    }
    if error.domain == "WebKitErrorDomain" {
      if error.code == 102 { return nil }
      if error.code == 103 { return "This port is blocked for safety" }
    }
    return error.localizedDescription
  }

  /// The certificate problems a person may choose to go past, in T3's words.
  static func certificateReason(for error: NSError) -> String? {
    guard error.domain == NSURLErrorDomain else { return nil }
    return switch error.code {
    case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot: "No trusted authority issued this certificate, or it is for another address."
    case NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid: "This certificate has expired or is not valid yet."
    default: nil
    }
  }
}

/// Something a page asks, shown in the panel over the page instead of in a window of its own.
struct Prompt: Identifiable {
  enum Kind: Equatable {
    case alert(String)
    case confirm(String)
    case question(String, initial: String)
    case signIn(isRetry: Bool)
    case permission(String)
    case openApp(URL)
  }

  let id = UUID()
  let kind: Kind
  let host: String
  let answer: (_ accepted: Bool, _ first: String, _ second: String) -> Void
}

/// A file a page sent instead of a page.
struct PageDownload: Identifiable {
  enum State: Equatable { case running, done, failed(String) }
  let id: ObjectIdentifier
  var name: String
  var host: String
  var file: URL?
  var state = State.running

  /// The name to save under, so that nothing already there is written over.
  static func destination(for name: String, in folder: URL, exists: (URL) -> Bool) -> URL {
    var clean = name.replacing("/", with: "-").replacing(":", with: "-")
    while clean.hasPrefix(".") { clean.removeFirst() }
    if clean.isEmpty { clean = "download" }
    let base = (clean as NSString).deletingPathExtension, ending = (clean as NSString).pathExtension
    var url = folder.appending(path: clean)
    var number = 1
    while exists(url) {
      number += 1
      url = folder.appending(path: ending.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ending)")
    }
    return url
  }
}
