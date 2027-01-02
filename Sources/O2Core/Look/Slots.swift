/// Where a row that is dragged along a list would land, and how far the others step aside for it.
/// Rows are told by their index in the list as it stands, with the dragged ones still in it.
package nonisolated struct Slots {
  package enum Place: Equatable {
    /// Before the row with this index, or after the last one. Its own first index is where it came from.
    case before(Int)
    /// In the folded group that this row is the heading of.
    case into(Int)
  }

  package let heights: [Double]
  /// The dragged row, and for a group those that come along.
  package let block: Range<Int>

  package init(heights: [Double], block: Range<Int>) {
    self.heights = heights
    self.block = block
  }

  package var home: Place { .before(block.lowerBound) }
  package var blockHeight: Double { heights[block].reduce(0, +) }

  /// The place nearest to where the top of the dragged row is.
  package func nearest(to top: Double, allows: (Int) -> Bool, takes: (Int) -> Bool) -> Place {
    var (best, distance, y) = (home, Double.infinity, 0.0)
    func consider(_ place: Place, at position: Double) {
      let next = abs(position - top)
      if next < distance { (best, distance) = (place, next) }
    }
    for index in 0...heights.count {
      if index == block.lowerBound || !(block.lowerBound...block.upperBound).contains(index) && allows(index) { consider(.before(index), at: y) }
      guard index < heights.count, !block.contains(index) else { continue }
      if takes(index) { consider(.into(index), at: y + heights[index] / 2) }
      y += heights[index]
    }
    return best
  }

  /// How far each row moves to leave room at a place.
  package func shifts(for place: Place) -> [Double] {
    let gap = switch place {
    case .before(let index): index
    case .into(let index): index + 1
    }
    let height = blockHeight
    return heights.indices.map { index in
      if block.contains(index) { return 0 }
      if index < block.lowerBound { return index >= gap ? height : 0 }
      return index < gap ? -height : 0
    }
  }

  /// Where the top of the dragged row is once it is in place.
  package func top(of place: Place) -> Double {
    let gap = switch place {
    case .before(let index): index
    case .into(let index): index + 1
    }
    return heights.indices.reduce(0) { $0 + ($1 < gap && !block.contains($1) ? heights[$1] : 0) }
  }
}
