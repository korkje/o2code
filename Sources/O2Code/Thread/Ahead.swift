import AppKit
import O2Core

/// Where the thread's width is going while the panel beside it opens or closes. What depends on the width
/// is then made for its end at once and slides there, instead of changing its mind along the way.
@Observable final class Ahead {
  /// The width to come. Nil when nothing moves.
  private(set) var width: Double?
  /// Where the move began. One that turns around began where the last was going, since the panel jumps there first.
  @ObservationIgnored private var from = 0.0
  @ObservationIgnored var now = 0.0
  /// How wide the panel was when it was last seen.
  @ObservationIgnored var panel: Double?
  @ObservationIgnored private var arrival: Task<Void, Never>?

  func go(by change: Double) {
    // Someone pulling at the window changes the width in another way too.
    guard now > 0, !NSApp.windows.contains(where: \.inLiveResize) else { return }
    from = width ?? now
    width = from + change
    arrival?.cancel()
    arrival = Task { [weak self] in
      // A little longer than the panel takes.
      try? await Task.sleep(for: .milliseconds(450))
      if !Task.isCancelled { self?.width = nil }
    }
  }

  /// The room to keep for the card, which goes along with the panel, so what stands beside it moves one way only.
  func reserve(in current: Double, showsDetails: Bool) -> Double {
    let end = Column.reserve(for: width ?? current, showsDetails: showsDetails)
    guard let width, width != from else { return end }
    let start = Column.reserve(for: from, showsDetails: showsDetails)
    return start + (end - start) * min(1, max(0, (current - from) / (width - from)))
  }

  /// Whether a card that stands beside the text belongs there now. One that comes back waits until the panel is gone.
  func showsCard(in current: Double) -> Bool {
    guard let width else { return true }
    return current >= width - 30 || min(from, current) >= Column.reserveFrom
  }
}
