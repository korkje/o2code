import Foundation

/// A long thread at a glance: one mark for each message a person wrote, to jump to.
@Observable package final class ThreadMap {
  package struct Stop: Equatable, Identifiable {
    package let id: String
    package let question: String
    package var answer: String?

    package init(id: String, question: String, answer: String? = nil) {
      self.id = id
      self.question = question
      self.answer = answer
    }
  }

  package static weak var front: ThreadMap?

  package private(set) var stops: [Stop] = []
  /// The one the reader is at.
  package private(set) var current: Int?
  /// The one the pointer is over.
  package var pointed: Int?
  /// Whether the newest is in view, or close to it.
  package private(set) var isAtEnd = true
  package func stand(atEnd: Bool) { if atEnd != isAtEnd { isAtEnd = atEnd } }
  @ObservationIgnored package var goToEnd: () -> Void = {}
  @ObservationIgnored package var go: (String) -> Void = { _ in }

  package init() {}

  package func show(_ next: [Stop]) { if next != stops { stops = next } }
  package func reach(_ index: Int?) { if index != current { current = index } }

  /// Up from the middle of an answer goes to its own question first.
  package func step(_ by: Int) { if let stop = stops[safe: (current ?? -1) + by] { go(stop.id) } }

  /// Which stop is nearest to a height, for stops spread evenly from the top to the bottom.
  nonisolated package static func index(at y: Double, of height: Double, count: Int) -> Int? {
    guard count > 0, height > 0 else { return nil }
    return min(count - 1, max(0, Int((y / height * Double(count)).rounded(.down))))
  }

  /// One line of what a message says, without its markup.
  package static func plain(_ text: String) -> String {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
    let start = String(text.prefix(1_500))
    guard let parsed = try? AttributedString(markdown: start, options: options) else { return start }
    // Paragraphs and list items follow each other without anything between them.
    var out = ""
    var block: PresentationIntent?
    for run in parsed.runs {
      if run.presentationIntent != block { out += " " }
      block = run.presentationIntent
      out += String(parsed[run.range].characters)
    }
    return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
