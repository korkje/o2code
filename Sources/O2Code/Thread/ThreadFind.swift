import AppKit
import O2Core
import SwiftUI

/// Finding text in one open thread.
@Observable final class ThreadFind {
  /// The one for the thread in the main area.
  static weak var front: ThreadFind?

  private(set) var isShown = false
  private(set) var matches: [NSRange] = []
  private(set) var index = 0
  fileprivate(set) var focusRequest = 0
  /// Older messages are still being fetched to look in.
  var isLoading = false
  var query = "" { didSet { if query != oldValue { search(moving: true) } } }

  @ObservationIgnored weak var text: TranscriptTextView?
  /// Brings a place in the text into view.
  @ObservationIgnored var reveal: (NSRange) -> Void = { _ in }
  /// Fetches the messages before those that are loaded.
  @ObservationIgnored var loadAll: () async -> Void = {}

  func show() {
    isShown = true
    focusRequest += 1
    search(moving: true)
  }

  func close() {
    isShown = false
    search(moving: false)
    text?.window?.makeFirstResponder(text)
  }

  func reset() {
    guard isShown, text?.window == nil else { return }
    (isShown, query) = (false, "")
    search(moving: false)
  }

  func step(_ by: Int) {
    guard !matches.isEmpty else { return isShown ? () : show() }
    let last = index
    index = (index + by + matches.count) % matches.count
    for place in [last, index] { mark(place) }
    reveal(matches[index])
  }

  /// The text changed under an open search.
  func refresh() { if isShown { search(moving: false) } }

  private func search(moving: Bool) {
    guard let text, let storage = text.textStorage else { return }
    let wanted = isShown ? query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    let current = matches.indices.contains(index) ? matches[index].location : nil
    let hadNone = matches.isEmpty
    matches = Self.ranges(of: wanted, in: storage)
    if moving {
      // The first one from where the reader is.
      let start = text.firstVisibleCharacter
      index = matches.firstIndex { $0.location >= start } ?? max(0, matches.count - 1)
      if !wanted.isEmpty, !isLoading {
        isLoading = true
        Task {
          await loadAll()
          isLoading = false
        }
      }
    } else if let current {
      index = matches.firstIndex { $0.location >= current } ?? max(0, matches.count - 1)
    }
    mark()
    // What was folded or not loaded yet may hold the first one.
    if moving || hadNone, matches.indices.contains(index) { reveal(matches[index]) }
  }

  /// As in T3, only in what was said. The commands an agent ran would drown that.
  nonisolated static func ranges(of wanted: String, in storage: NSAttributedString) -> [NSRange] {
    guard !wanted.isEmpty else { return [] }
    let text = storage.string as NSString
    var found: [NSRange] = []
    storage.enumerateAttribute(.said, in: NSRange(location: 0, length: text.length)) { value, said, _ in
      guard value != nil else { return }
      var place = said.location
      while place < NSMaxRange(said) {
        let range = text.range(of: wanted, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: place, length: NSMaxRange(said) - place))
        guard range.length > 0 else { break }
        found.append(range)
        place = NSMaxRange(range)
      }
    }
    return found
  }

  private func mark() {
    guard let text, let layout = text.layoutManager, let length = text.textStorage?.length else { return }
    for key in [NSAttributedString.Key.backgroundColor, .foregroundColor] { layout.removeTemporaryAttribute(key, forCharacterRange: NSRange(location: 0, length: length)) }
    for place in matches.indices { mark(place) }
  }

  private func mark(_ place: Int) {
    guard let layout = text?.layoutManager, let length = text?.textStorage?.length, NSMaxRange(matches[place]) <= length else { return }
    layout.addTemporaryAttribute(.backgroundColor, value: NSColor.findHighlightColor.withAlphaComponent(place == index ? 1 : 0.35), forCharacterRange: matches[place])
    if place == index {
      layout.addTemporaryAttribute(.foregroundColor, value: NSColor.black, forCharacterRange: matches[place])
    } else {
      layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: matches[place])
    }
  }
}

struct ThreadFindBar: View {
  @Bindable var find: ThreadFind
  @FocusState private var isFocused: Bool

  private var label: String {
    if find.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
    if find.matches.isEmpty { return find.isLoading ? "Searching…" : "Not found" }
    return "\(find.index + 1) of \(find.matches.count)"
  }

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField("Find in thread", text: $find.query)
        .textFieldStyle(.plain)
        .focused($isFocused)
        .onKeyPress(keys: [.return], phases: .down) { press in
          find.step(press.modifiers.contains(.shift) ? -1 : 1)
          return .handled
        }
        .onExitCommand { find.close() }
      Text(label).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
      Group {
        Button("Previous Match", systemImage: "chevron.up") { find.step(-1) }.disabled(find.matches.isEmpty)
        Button("Next Match", systemImage: "chevron.down") { find.step(1) }.disabled(find.matches.isEmpty)
        Button("Close", systemImage: "xmark") { find.close() }
      }
      .labelStyle(.iconOnly).buttonStyle(.borderless)
    }
    .padding(.horizontal, 12).frame(height: 36)
    .glassEffect()
    .onChange(of: find.focusRequest, initial: true) { isFocused = true }
    .accessibilityElement(children: .contain).accessibilityLabel("Find in thread")
  }
}
