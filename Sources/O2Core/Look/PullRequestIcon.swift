import SwiftUI

/// The sign everyone knows from GitHub, which SF Symbols lacks: a branch with an arrow back to the other.
package struct PullRequestIcon: View {
  private let size: Double
  package init(size: Double = 16) { self.size = size }

  package var body: some View {
    let scale = size / 16
    Path { path in
      for center in [CGPoint(x: 3, y: 3), CGPoint(x: 3, y: 13), CGPoint(x: 12, y: 13)] {
        path.addEllipse(in: CGRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4))
      }
      path.move(to: CGPoint(x: 3, y: 5))
      path.addLine(to: CGPoint(x: 3, y: 11))
      path.move(to: CGPoint(x: 12, y: 11))
      path.addLine(to: CGPoint(x: 12, y: 5.5))
      path.addQuadCurve(to: CGPoint(x: 9.5, y: 3), control: CGPoint(x: 12, y: 3))
      path.addLine(to: CGPoint(x: 7, y: 3))
      path.move(to: CGPoint(x: 9, y: 0.8))
      path.addLine(to: CGPoint(x: 6.8, y: 3))
      path.addLine(to: CGPoint(x: 9, y: 5.2))
    }
    .applying(CGAffineTransform(scaleX: scale, y: scale))
    .stroke(style: StrokeStyle(lineWidth: max(1, 1.3 * scale), lineCap: .round, lineJoin: .round))
    .frame(width: 15 * scale, height: size)
  }
}
