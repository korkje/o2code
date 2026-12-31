import O2Core
import SwiftUI

struct ThreadMapRail: View {
  let map: ThreadMap

  private static let spacing = 9.0

  var body: some View {
    GeometryReader { room in
      let height = min(Double(map.stops.count) * Self.spacing, room.size.height * 0.6)
      // Too many for the height share their marks, but the pointer still finds each.
      let marks = min(map.stops.count, max(1, Int(height / 5)))
      ZStack(alignment: .topLeading) {
        Canvas { context, size in
          for mark in 0..<marks {
            let stops = mark * map.stops.count / marks..<max(mark * map.stops.count / marks + 1, (mark + 1) * map.stops.count / marks)
            let isCurrent = map.current.map(stops.contains) ?? false
            let distance = map.pointed.map { abs($0 * marks / map.stops.count - mark) }
            let length = switch distance { case 0: 20.0; case 1: 14.0; case 2: 10.0; default: 8.0 }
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
        if let pointed = map.pointed, let stop = map.stops[safe: pointed] {
          preview(stop)
            .alignmentGuide(.top) { $0.height / 2 - (Double(pointed) + 0.5) * height / Double(map.stops.count) }
            .offset(x: 28).allowsHitTesting(false)
        }
      }
      .frame(maxHeight: .infinity, alignment: .leading).padding(.leading, 8)
      .animation(.easeOut(duration: 0.12), value: map.pointed)
    }
    .accessibilityElement().accessibilityLabel("Messages in this thread")
    .accessibilityValue(map.current.map { "\($0 + 1) of \(map.stops.count)" } ?? "\(map.stops.count)")
    .accessibilityAdjustableAction { map.step($0 == .increment ? 1 : -1) }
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
