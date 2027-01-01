import AppKit
import SwiftUI
import T3Kit

/// How things move, the same everywhere. What is done often or from the keyboard, such as going to
/// another thread, does not move at all. With Reduce Motion on, what would move fades instead.
package enum Motion {
  /// Something appears or goes where it is.
  package static let fade = Animation.easeOut(duration: 0.15)
  /// Something comes in from an edge or takes another place.
  package static var move: Animation { isReduced ? fade : .smooth(duration: 0.25) }
  /// A row opens, and what is below it makes room. Without motion that is a jump, not a slow one.
  package static var fold: Animation? { isReduced ? nil : .smooth(duration: 0.2) }
  package static let foldTime = 0.2

  package static var isReduced: Bool { pretendsReduced || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  /// For tests, which leave the Mac's own setting alone.
  package static var pretendsReduced = false

  package static func slide(from edge: Edge) -> AnyTransition { isReduced ? .opacity : .move(edge: edge).combined(with: .opacity) }
}

/// What slides up from the lower edge at its full size, pushing what is above it, and down again.
/// A transition would leave views of AppKit behind, such as the terminal's: those only follow a
/// change of place in the layout, and what is being removed has none any more.
package struct BottomDrawer<Content: View>: View {
  let isOpen: Bool
  /// What it belongs to. Going to another one shows its drawer as it is, without a move.
  let owner: Ref?
  @ViewBuilder let content: Content
  @State private var isThere = false
  @State private var part = 0.0
  @State private var arrived = ContinuousClock.now

  package init(isOpen: Bool, of owner: Ref?, @ViewBuilder content: () -> Content) { (self.isOpen, self.owner, self.content) = (isOpen, owner, content()) }

  package var body: some View {
    Group {
      if isThere {
        Drawer(part: part) { content.fadesIn(Motion.isReduced) }.clipped()
          .onAppear { move(to: isOpen ? 1 : 0) }
      }
    }
    .onChange(of: owner, initial: true) { arrived = .now }
    .onChange(of: isOpen, initial: true) {
      if ContinuousClock.now - arrived < .milliseconds(200) {
        (isThere, part) = (isOpen, isOpen ? 1 : 0)
      } else if isOpen, !isThere {
        isThere = true
      } else {
        move(to: isOpen ? 1 : 0)
      }
    }
  }

  private func move(to end: Double) {
    guard part != end else { return }
    withAnimation(Motion.isReduced ? nil : Motion.move) { part = end } completion: { if !isOpen { isThere = false } }
  }
}

private struct Drawer: Layout {
  var part: Double
  var animatableData: Double {
    get { part }
    set { part = newValue }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let full = subviews.first?.sizeThatFits(proposal) ?? .zero
    return CGSize(width: full.width, height: full.height * part)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let drawer = subviews.first else { return }
    let full = drawer.sizeThatFits(ProposedViewSize(width: bounds.width, height: proposal.height))
    drawer.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: full.height))
  }
}

extension View {
  /// Comes in with a short fade each time it is made, so a page or card does not pop into place.
  /// It goes at once: what takes its place should not have to wait.
  package func fadesIn(_ isNew: Bool = true) -> some View { modifier(FadesIn(isNew: isNew)) }
}

private struct FadesIn: ViewModifier {
  let isNew: Bool
  @State private var isIn = false

  func body(content: Content) -> some View {
    content.opacity(isIn || !isNew ? 1 : 0).onAppear { withAnimation(Motion.fade) { isIn = true } }
  }
}
