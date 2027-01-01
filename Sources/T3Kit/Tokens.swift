import Foundation

public enum Tokens {
  /// "25.8K", as T3 Code rounds them.
  public static func short(_ value: Double) -> String {
    if abs(value.rounded()) < 1000 { return String(Int(value.rounded())) }
    let suffixes = ["K", "M", "B", "T"]
    var unit = 0
    // The unit is chosen after rounding, so 999,999 reads 1M rather than 1000K.
    while abs(value) / pow(1000, Double(unit + 1)) >= 999.5, unit < suffixes.count - 1 { unit += 1 }
    let magnitude = abs(value) / pow(1000, Double(unit + 1))
    let digits = magnitude >= 100 ? 0 : magnitude >= 10 ? 1 : 2
    // Rounds the count itself half up, since formatting a fraction rounds its binary value.
    let rounded = (abs(value) / pow(10, Double(3 * (unit + 1) - digits))).rounded() / pow(10, Double(digits))
    var text = String(format: "%.\(digits)f", value < 0 ? -rounded : rounded)
    if digits > 0, text.hasSuffix("." + String(repeating: "0", count: digits)) { text.removeLast(digits + 1) }
    return text + suffixes[unit]
  }
}
