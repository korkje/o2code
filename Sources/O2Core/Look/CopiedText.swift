import Foundation

/// What a selection in a conversation is as plain text.
package enum CopiedText {
  package static func plain(_ text: String) -> String {
    // Pictures and icons are only there for the eye, and a break inside a paragraph is a line of its own elsewhere.
    text.replacing("\u{FFFC}\u{2009}\u{2060}", with: "").replacing("\u{FFFC}", with: "").replacing("\u{2028}", with: "\n")
  }
}
