import AppKit
import Observation
import SwiftUI
import T3Kit

/// Something a part draws inside a thread where text would be, such as a chart or a diagram. The
/// thread keeps room for it across the whole column, as tall as `height`, and moves when that changes.
@Observable package final class InlineItem: Identifiable {
  package let id: String
  /// What VoiceOver, copying and finding see in its place.
  package let name: String
  package var height: Double { didSet { if height != oldValue { resized() } } }
  @ObservationIgnored package var resized: () -> Void = {}
  private let make: (InlineItem) -> AnyView

  package init(id: String, name: String, height: Double, view: @escaping (InlineItem) -> some View) {
    self.id = id
    self.name = name
    self.height = height
    make = { AnyView(view($0)) }
  }

  package var view: AnyView { make(self) }
}
