import Foundation

/// What a click inside the transcript does. Travels as a link, so the text view handles the
/// pointer, the keyboard and VoiceOver.
struct TranscriptAction: Equatable {
  enum Kind: String {
    /// Folds or unfolds a row.
    case toggle
    /// Opens the changes of a turn.
    case diff
    /// Acts on the entry with this id.
    case copy, edit, reply, implement, implementElsewhere, savePlan
    /// Acts on the run with this id.
    case fork, resume
    /// Opens a subagent's conversation.
    case thread
    /// A button another part put under a message: its id, a space, and the entry's id.
    case custom
    /// Shows a picture in full.
    case picture
    /// Plays the attachment with this id, or shows it.
    case play, attachment
  }

  let kind: Kind
  let value: String

  init(_ kind: Kind, _ value: String) {
    self.kind = kind
    self.value = value
  }

  var url: URL {
    var parts = URLComponents()
    parts.scheme = "o2"
    parts.host = kind.rawValue
    parts.queryItems = [.init(name: "id", value: value)]
    return parts.url!
  }

  init?(_ url: URL) {
    guard url.scheme == "o2", let kind = url.host().flatMap(Kind.init),
      let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
    else { return nil }
    self.init(kind, value)
  }
}
