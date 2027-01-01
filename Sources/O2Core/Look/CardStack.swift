import SwiftUI

/// The rows of the details card. A row knows only while it is drawn whether it has anything to show,
/// so the lines between the sections follow the heights: no line without rows on both sides.
package struct CardStack: Layout {
  package enum Part { case row, line, whenEmpty }
  package struct Role: LayoutValueKey { package static let defaultValue = Part.row }

  package init() {}

  package struct Place: Equatable { package var y: Double, height: Double }

  /// Nil for what stays hidden.
  package static func places(_ parts: [(part: Part, height: Double)]) -> (places: [Place?], height: Double) {
    var places = [Place?](repeating: nil, count: parts.count)
    var y = 0.0
    var line: Int?
    var hasRows = false
    for (index, item) in parts.enumerated() {
      switch item.part {
      case .line: if hasRows { line = index }
      case .row where item.height > 0:
        if let found = line {
          places[found] = Place(y: y + 6, height: 1)
          y += 13
        } else if hasRows {
          y += 2
        }
        line = nil
        hasRows = true
        places[index] = Place(y: y, height: item.height)
        y += item.height
      default: break
      }
    }
    if !hasRows, let index = parts.firstIndex(where: { $0.part == .whenEmpty }) {
      places[index] = Place(y: 0, height: parts[index].height)
      y = parts[index].height
    }
    return (places, y)
  }

  private func places(_ subviews: Subviews, width: Double?) -> (places: [Place?], height: Double) {
    Self.places(subviews.map { view in
      let part = view[Role.self]
      return (part, part == .line ? 1 : view.sizeThatFits(ProposedViewSize(width: width.map { CGFloat($0) }, height: nil)).height)
    })
  }

  package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width.map(Double.init) ?? subviews.map { Double($0.sizeThatFits(.unspecified).width) }.max() ?? 0
    return CGSize(width: width, height: places(subviews, width: width).height)
  }

  package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (view, place) in zip(subviews, places(subviews, width: bounds.width).places) {
      let size = place.map { ProposedViewSize(width: bounds.width, height: $0.height) }
      view.place(at: CGPoint(x: bounds.minX, y: bounds.minY + (place?.y ?? 0)), proposal: size ?? .zero)
    }
  }
}

/// The name above a section of the details card, with what can be done about all of it.
package struct CardHeading<Actions: View>: View {
  private let title: String
  private let actions: Actions

  package init(_ title: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
    self.title = title
    self.actions = actions()
  }

  package var body: some View {
    HStack(spacing: 10) {
      Text(title).font(.caption.weight(.medium)).lineLimit(1).accessibilityAddTraits(.isHeader)
      Spacer(minLength: 4)
      actions.labelStyle(.iconOnly).buttonStyle(.borderless).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
    .foregroundStyle(.secondary)
    .padding(.horizontal, 8).padding(.vertical, 4)
  }
}
