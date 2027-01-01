import Foundation

/// The version of T3 Code this app follows and is tested with. dev/t3-try.py changes it.
public enum T3Version {
  public static let tested = "0.1.18"

  /// Whether a server is newer than what the app is tested with. A nightly counts as the version it leads to.
  public static func isNewer(_ version: String, than tested: String = tested) -> Bool {
    guard let version = numbers(version), let tested = numbers(tested) else { return false }
    return tested.lexicographicallyPrecedes(version)
  }

  public static func isOlder(_ version: String, than tested: String = tested) -> Bool {
    guard let version = numbers(version), let tested = numbers(tested) else { return false }
    return version.lexicographicallyPrecedes(tested)
  }

  private static func numbers(_ text: String) -> [Int]? {
    let parts = text.drop { $0 == "v" }.prefix { $0 != "-" && $0 != "+" }.split(separator: ".").map { Int($0) }
    return parts.isEmpty || parts.contains(nil) ? nil : parts.compactMap(\.self)
  }
}
