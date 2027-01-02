import Foundation

/// A move to a place that may itself move on meanwhile: fast at first and then ever slower.
package enum Glide {
  /// Most of the way takes about 0.2 seconds, whatever the screen's frame rate.
  private static let pace = 0.07

  /// Where the next frame is, in half points so that text stays sharp. It always gets nearer.
  package static func next(from place: Double, to end: Double, after time: Double) -> Double {
    let way = end - place
    guard way > 0.5 else { return end }
    let step = (way * (1 - exp(-time / pace)) * 2).rounded() / 2
    return min(end, place + max(step, 0.5))
  }
}
