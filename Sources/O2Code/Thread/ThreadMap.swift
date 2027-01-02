import O2Core
import SwiftUI

struct ThreadMapRail: View {
  let map: ThreadMap

  private static let spacing = 9.0
  private static let markLength = 8.0, arrowSize = 20.0
  /// Puts the middle of an arrow over the middle of the marks.
  private static let arrowInset = (markLength - arrowSize) / 2
  @State private var isNear = false

  var body: some View {
    GeometryReader { room in
      let height = min(Double(map.stops.count) * Self.spacing, room.size.height * 0.6)
      // Too many for the height share their marks, but the pointer still finds each.
      let marks = min(map.stops.count, max(1, Int(height / 5)))
      Canvas { context, size in
        for mark in 0..<marks {
          let stops = mark * map.stops.count / marks..<max(mark * map.stops.count / marks + 1, (mark + 1) * map.stops.count / marks)
          let isCurrent = map.current.map(stops.contains) ?? false
          let distance = map.pointed.map { abs($0 * marks / map.stops.count - mark) }
          let length = switch distance { case 0: 20.0; case 1: 14.0; case 2: 10.0; default: Self.markLength }
          let y = (Double(mark) + 0.5) * size.height / Double(marks)
          context.fill(
            Path(roundedRect: CGRect(x: 0, y: y - 1, width: length, height: 2), cornerRadius: 1),
            with: .color(.primary.opacity(isCurrent ? 0.6 : distance == 0 ? 0.45 : 0.18)))
        }
      }
      .frame(width: 24, height: height)
      .contentShape(.rect)
      .onContinuousHover { phase in
        if case .active(let point) = phase { map.pointed = ThreadMap.index(at: point.y, of: height, count: map.stops.count) } else { map.pointed = nil }
      }
      .gesture(SpatialTapGesture().onEnded { tap in
        if let index = ThreadMap.index(at: tap.location.y, of: height, count: map.stops.count) { map.go(map.stops[index].id) }
      })
      .overlay(alignment: .topLeading) { arrow("Previous Message", "chevron.up", by: -1).offset(x: Self.arrowInset, y: -24) }
      .overlay(alignment: .topLeading) { arrow("Next Message", "chevron.down", by: 1).offset(x: Self.arrowInset, y: height + 4) }
      // The arrows are part of what the pointer has to stay over.
      .background(alignment: .topLeading) { Color.clear.frame(width: 32 - Self.arrowInset, height: height + 48).contentShape(.rect).offset(x: Self.arrowInset, y: -24).onHover { isNear = $0 } }
      // Beside the marks and no part of their size, or they would move away from under the pointer.
      .overlay(alignment: .topLeading) {
        if let pointed = map.pointed, let stop = map.stops[safe: pointed] {
          // Without a height of its own its middle is where it is put, beside the mark.
          preview(stop).fixedSize().frame(height: 0)
            .offset(x: 28, y: (Double(pointed) + 0.5) * height / Double(map.stops.count)).allowsHitTesting(false)
        }
      }
      .frame(maxHeight: .infinity, alignment: .leading).padding(.leading, 8)
      .animation(Motion.fade, value: isNear)
      // Only as it comes and goes. From one message to the next, two texts would show through each other.
      .animation(Motion.fade, value: map.pointed == nil)
    }
    .accessibilityElement().accessibilityLabel("Messages in this thread")
    .accessibilityValue(map.current.map { "\($0 + 1) of \(map.stops.count)" } ?? "\(map.stops.count)")
    .accessibilityAdjustableAction { map.step($0 == .increment ? 1 : -1) }
  }

  private func arrow(_ title: String, _ symbol: String, by step: Int) -> some View {
    let isPossible = map.stops.indices.contains((map.current ?? -1) + step)
    return Button(title, systemImage: symbol) { map.step(step) }
      .labelStyle(.iconOnly).buttonStyle(.borderless).font(.caption.weight(.semibold)).frame(width: Self.arrowSize, height: Self.arrowSize)
      .disabled(!isPossible).opacity(isNear || map.pointed != nil ? 1 : 0).help(title).accessibilityHidden(true)
  }

  private func preview(_ stop: ThreadMap.Stop) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(stop.question.isEmpty ? "Attachments" : ThreadMap.plain(stop.question)).fontWeight(.medium).lineLimit(1)
      if let answer = stop.answer { Text(ThreadMap.plain(answer)).foregroundStyle(.secondary).lineLimit(3) }
    }
    .padding(12).frame(width: 320, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 12))
  }
}
