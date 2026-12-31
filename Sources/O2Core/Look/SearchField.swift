import SwiftUI

/// The one look for searching and filtering inside the window: a glass to know it by, and a way to clear it.
package struct SearchField: View {
  private let prompt: String
  @Binding private var text: String
  private let focus: FocusState<Bool>.Binding?
  @FocusState private var ownFocus: Bool

  /// `focus` is for places that move the keyboard here themselves.
  package init(_ prompt: String, text: Binding<String>, focus: FocusState<Bool>.Binding? = nil) {
    self.prompt = prompt
    _text = text
    self.focus = focus
  }

  package var body: some View {
    let isFocused = focus ?? $ownFocus
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField(prompt, text: $text, prompt: Text(prompt)).textFieldStyle(.plain).labelsHidden().focused(isFocused).accessibilityLabel(prompt)
      if !text.isEmpty {
        Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
          .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Clear")
      }
    }
    .padding(.horizontal, 9).frame(height: 28)
    .background(.quinary, in: .capsule)
    .overlay { Capsule().strokeBorder(Color.accentColor.opacity(isFocused.wrappedValue ? 0.6 : 0), lineWidth: 2) }
    .contentShape(.capsule).onTapGesture { isFocused.wrappedValue = true }
  }
}

extension Text {
  /// Words from a server that name a command between backticks, without letting them bring links or other styling.
  package init(naming text: String) {
    let parts = text.components(separatedBy: "`")
    guard parts.count % 2 == 1 else { self.init(verbatim: text); return }
    var shown = AttributedString()
    for (index, part) in parts.enumerated() {
      var piece = AttributedString(part)
      if index % 2 == 1 { piece.inlinePresentationIntent = .code }
      shown += piece
    }
    self.init(shown)
  }
}
