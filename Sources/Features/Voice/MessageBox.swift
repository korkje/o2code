import AppKit
import O2Core

/// The message box's own text view. Writing through it keeps the person's caret where it is, which
/// setting `model.draft` doesn't.
enum MessageBox {
  static func field(_ model: AppModel) -> NSTextView? {
    guard let field = Extensions.app.messageField?(model), field.string == model.draft else { return nil }
    return field
  }

  static func apply(_ change: LiveText.Change, to field: NSTextView) {
    let selection = field.selectedRange()
    field.insertText(change.text, replacementRange: change.range)
    let moved = LiveText.selection(selection, after: change)
    field.setSelectedRange(moved)
    field.scrollRangeToVisible(moved)
  }
}
