import AppKit
import SwiftUI

/// Widths shared by the transcript, the composer and the details card, so they line up.
package enum Column {
  /// As wide as the person wants messages to be.
  package static var text: Double {
    switch Choices.shared.chatWidth {
    case .comfortable: 720
    case .wide: 1152
    case .full: .infinity
    }
  }
  package nonisolated static let margin = 24.0
  package nonisolated static let card = 270.0

  /// The least width with room for the card beside the text.
  package nonisolated static let reserveFrom = 480 + card + 3 * margin

  /// Room kept free on the right for the details card. None when the window is too narrow for both.
  package nonisolated static func reserve(for width: Double, showsDetails: Bool) -> Double {
    showsDetails && width >= reserveFrom ? card + margin : 0
  }
}

/// A colour that says something, such as green for passed. On a selected row, which is a strong colour
/// itself, it gives way to the colour of the text there.
package struct SignalColor: ShapeStyle {
  let color: Color
  package init(_ color: Color) { self.color = color }

  package func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
    environment.backgroundProminence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(color)
  }
}

/// For small marks that stand in every row, where the system's green and purple shout. T3's shades.
extension Color {
  package static let softGreen = soft(0x009966, 0x5EE9B5)
  package static let softPurple = soft(0x7F22FE, 0xC4B4FF)
  package static let softRed = soft(0xE7000B, 0xFFA2A2)

  private static func soft(_ light: Int, _ dark: Int) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, value = isDark ? dark : light
      let part = { (shift: Int) in CGFloat(value >> shift & 0xFF) / 255 }
      return NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: isDark ? 0.9 : 1)
    })
  }
}

/// Added and removed lines.
package struct Counts: View {
  let added: Int
  let removed: Int

  package init(added: Int, removed: Int) {
    self.added = added
    self.removed = removed
  }

  package var body: some View {
    HStack(spacing: 5) {
      Text("+\(added)").foregroundStyle(SignalColor(.green))
      Text("−\(removed)").foregroundStyle(SignalColor(.red))
    }
    .font(.callout).monospacedDigit()
  }
}

/// Rows of the details card that light up under the pointer.
package struct CardButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false
  package init() {}
  package func makeBody(configuration: Configuration) -> some View {
    configuration.label.padding(.horizontal, 8).padding(.vertical, 5)
      .background(.primary.opacity(configuration.isPressed ? 0.12 : isHovered && isEnabled ? 0.07 : 0), in: .rect(cornerRadius: 8))
      .opacity(isEnabled ? 1 : 0.4)
      .contentShape(.rect).onHover { isHovered = $0 }
  }
}

/// Shows the rest of a list in the details card. It stands above what it shows, so the same place folds it again.
package struct CardMoreRow: View {
  private let count: Int
  private let isOpen: Bool
  private let toggle: () -> Void

  package init(_ count: Int, isOpen: Bool, toggle: @escaping () -> Void) { (self.count, self.isOpen, self.toggle) = (count, isOpen, toggle) }

  package var body: some View {
    Button { withAnimation(Motion.fold, toggle) } label: {
      Label(isOpen ? "Show Less" : "Show \(count) More", systemImage: isOpen ? "chevron.up" : "chevron.down")
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
    }
    .buttonStyle(CardButtonStyle()).foregroundStyle(.secondary)
  }
}

package struct CardLabelStyle: LabelStyle {
  package init() {}
  package func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 8) {
      configuration.icon.foregroundStyle(.secondary).frame(width: 18)
      configuration.title
    }
  }
}

extension NSView {
  /// The first view of a kind in here, for checks that need the real control.
  package func first<Kind: NSView>(_ kind: Kind.Type) -> Kind? {
    if let found = self as? Kind { return found }
    for child in subviews { if let found = child.first(kind) { return found } }
    return nil
  }
}
