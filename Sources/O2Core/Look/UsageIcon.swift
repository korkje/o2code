import SwiftUI

/// Three thin bars of uneven height. The bars in SF Symbols are outlined and rise in steps, which reads as signal strength.
package struct UsageIcon: View {
  package init() {}

  package var body: some View {
    Path { path in
      for (x, top) in [(2.5, 9.0), (8, 2), (13.5, 6)] {
        path.move(to: CGPoint(x: x, y: 14))
        path.addLine(to: CGPoint(x: x, y: top))
      }
    }
    .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
    .frame(width: 16, height: 16)
  }
}
