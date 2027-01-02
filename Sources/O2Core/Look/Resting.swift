import CoreGraphics

/// When a card may open beside what the pointer rests on. Somebody who clicks, scrolls or types has
/// what they came for, so nothing opens until the pointer has gone elsewhere and rests again.
package struct Resting {
  private var sentAwayAt: CGPoint?
  private var closedAt: ContinuousClock.Instant?

  package init() {}

  /// A click, a scroll or a key, with the pointer here.
  package mutating func sendAway(at place: CGPoint) { (sentAwayAt, closedAt) = (place, nil) }

  /// The pointer left and the card closed.
  package mutating func close(at time: ContinuousClock.Instant) { closedAt = time }

  /// Not when the list moved and brought another row under a pointer that stayed.
  package func mayOpen(at place: CGPoint) -> Bool { sentAwayAt.map { !Self.isStill(from: $0, to: place) } ?? true }

  /// From row to row the next card follows at once when one is open or was a moment ago.
  package func isFollowing(isOpen: Bool, at time: ContinuousClock.Instant) -> Bool {
    isOpen || closedAt.map { time - $0 < .milliseconds(400) } == true
  }

  package static func isStill(from: CGPoint, to: CGPoint) -> Bool { hypot(to.x - from.x, to.y - from.y) < 3 }
}
