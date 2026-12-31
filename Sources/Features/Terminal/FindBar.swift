import AppKit
import SwiftTerm

/// The terminal's find bar. SwiftTerm's own has more controls than a split pane is wide.
final class FindBar: NSGlassEffectView, TerminalFindBar, NSSearchFieldDelegate {
  weak var findBarDelegate: TerminalFindBarDelegate?
  private let field = NSSearchField()
  private let count = NSTextField(labelWithString: "")
  private lazy var previous = button("chevron.up", "Previous Match", #selector(stepBack))
  private lazy var next = button("chevron.down", "Next Match", #selector(stepOn))

  var searchText: String {
    get { field.stringValue }
    set { field.stringValue = newValue }
  }
  let options = SearchOptions()
  let showsMatchCount = true

  init() {
    super.init(frame: .zero)
    field.delegate = self
    field.placeholderString = "Find"
    field.setAccessibilityLabel("Find in terminal")
    // Return and the arrows step through matches, so typing must not wait for Return.
    field.sendsSearchStringImmediately = true
    count.textColor = .secondaryLabelColor
    count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    count.usesSingleLineMode = true
    count.lineBreakMode = .byTruncatingTail
    // The field gives way before the count does.
    count.setContentCompressionResistancePriority(.init(495), for: .horizontal)
    let stack = NSStackView(views: [field, count, previous, next, button("xmark", "Close", #selector(dismiss))])
    stack.spacing = 4
    stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 8)
    // A label stretched to the field's height would draw at its top.
    count.setContentHuggingPriority(.required, for: .vertical)
    contentView = stack
    cornerRadius = 16
    // As wide as this where the pane allows, and above the stack's own hugging.
    let wide = field.widthAnchor.constraint(equalToConstant: 180)
    wide.priority = .init(490)
    NSLayoutConstraint.activate([wide, field.widthAnchor.constraint(greaterThanOrEqualToConstant: 70), heightAnchor.constraint(equalToConstant: 32)])
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Find in terminal")
    setFindStatus(.none)
  }

  required init?(coder: NSCoder) { nil }

  private func button(_ symbol: String, _ name: String, _ action: Selector) -> NSButton {
    let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: name)!, target: self, action: action)
    button.isBordered = false
    button.toolTip = name
    NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 20), button.heightAnchor.constraint(equalToConstant: 24)])
    button.setAccessibilityLabel(name)
    return button
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .arrow)
  }

  func focusSearchField() {
    window?.makeFirstResponder(field)
  }

  func setFindStatus(_ status: TerminalFindStatus) {
    switch status {
    case .none: count.stringValue = ""
    case .found: break
    case .matches(let current, let total, let capped):
      let all = "\(total)\(capped ? "+" : "")"
      count.stringValue = current > 0 ? "\(current)/\(all)" : all
    case .notFound: count.stringValue = "Not found"
    case .message(let message): count.stringValue = message
    }
    let empty = status == .none || status == .notFound
    previous.isEnabled = !empty
    next.isEnabled = !empty
    count.isHidden = count.stringValue.isEmpty
  }

  /// Selects the match nearest the prompt, which is where T3 starts.
  func newest() {
    guard !searchText.isEmpty else { return }
    (superview as? TerminalView)?.selectNone()
    findBarDelegate?.findBar(self, findNext: false)
  }

  func controlTextDidChange(_ notification: Notification) {
    if searchText.isEmpty { findBarDelegate?.findBarSearchTextChanged(self) } else { newest() }
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.insertNewline(_:)):
      findBarDelegate?.findBar(self, findNext: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
    case #selector(NSResponder.insertLineBreak(_:)): findBarDelegate?.findBar(self, findNext: false)
    case #selector(NSResponder.cancelOperation(_:)): dismiss()
    default: return false
    }
    return true
  }

  @objc private func stepBack() { findBarDelegate?.findBar(self, findNext: false) }
  @objc private func stepOn() { findBarDelegate?.findBar(self, findNext: true) }
  @objc private func dismiss() { findBarDelegate?.findBarClose(self) }
}
