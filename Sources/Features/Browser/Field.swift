import AppKit
import SwiftUI

/// The editor of the browser's fields. Shortcuts know the browser by the type name of what has the keyboard.
final class FieldEditor: NSTextView {}

private final class EntryCell: NSTextFieldCell {
  private lazy var editor: FieldEditor = {
    let editor = FieldEditor()
    editor.isFieldEditor = true
    return editor
  }()

  override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
}

private final class Entry: NSTextField {
  override class var cellClass: AnyClass? {
    get { EntryCell.self }
    set {}
  }

  var onFocus: (Bool) -> Void = { _ in }

  override func becomeFirstResponder() -> Bool {
    let took = super.becomeFirstResponder()
    if took {
      onFocus(true)
      // After the click that gave it the keyboard has placed the cursor.
      DispatchQueue.main.async { [weak self] in self?.currentEditor()?.selectAll(nil) }
    }
    return took
  }
}

/// A one-line field. `focus` going up gives it the keyboard.
struct Field: NSViewRepresentable {
  @Binding var text: String
  let prompt: String
  var focus = 0
  var isPlain = false
  var onSubmit: (NSEvent.ModifierFlags) -> Void = { _ in }
  var onCancel: () -> Void = {}
  var onFocus: (Bool) -> Void = { _ in }

  func makeNSView(context: Context) -> NSTextField {
    let field = Entry()
    field.delegate = context.coordinator
    field.lineBreakMode = .byTruncatingTail
    field.cell?.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.isEditable = true
    field.isSelectable = true
    field.font = .systemFont(ofSize: NSFont.systemFontSize)
    if isPlain {
      field.isBordered = false
      field.drawsBackground = false
      field.focusRingType = .none
    } else {
      field.bezelStyle = .roundedBezel
    }
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.field = self
    (field as? Entry)?.onFocus = { [weak coordinator = context.coordinator] in coordinator?.field.onFocus($0) }
    field.placeholderString = prompt
    field.setAccessibilityLabel(prompt)
    if field.stringValue != text { field.stringValue = text }
    if context.coordinator.focus != focus {
      context.coordinator.focus = focus
      DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var field: Field
    var focus = 0
    init(_ field: Field) { self.field = field }

    func controlTextDidChange(_ notification: Notification) {
      if let view = notification.object as? NSTextField { field.text = view.stringValue }
    }

    func controlTextDidEndEditing(_ notification: Notification) { field.onFocus(false) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.insertNewline(_:)):
        field.onSubmit(NSApp.currentEvent?.modifierFlags ?? [])
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        field.onCancel()
        return true
      default: return false
      }
    }
  }
}
