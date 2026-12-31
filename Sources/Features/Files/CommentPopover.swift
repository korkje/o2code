import AppKit
import SwiftUI

/// The small box where a comment on lines is written.
final class CommentPopover: NSObject, NSPopoverDelegate {
  /// The one that is open, so it is not lost when its row is reused.
  private static var current: CommentPopover?
  private let popover = NSPopover()
  private let save: (String) -> Void

  private init(save: @escaping (String) -> Void) {
    self.save = save
    super.init()
  }

  static func show(
    _ title: String, text: String = "", at rect: NSRect, of view: NSView, save: @escaping (String) -> Void, remove: (() -> Void)? = nil
  ) {
    current?.popover.close()
    let owner = CommentPopover(save: save)
    let editor = CommentEditor(
      title: title, text: text,
      save: { [weak owner] in owner?.finish($0) },
      cancel: { [weak owner] in owner?.popover.close() },
      remove: remove.map { remove in
        { [weak owner] in
          remove()
          owner?.popover.close()
        }
      })
    owner.popover.contentViewController = NSHostingController(rootView: editor)
    owner.popover.behavior = .semitransient
    owner.popover.delegate = owner
    current = owner
    owner.popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
  }

  private func finish(_ text: String) {
    save(text)
    popover.close()
  }

  /// For dev/studio.sh, which cannot type into a popover it never shows.
  static func submit(_ text: String) -> Bool {
    guard let current else { return false }
    current.finish(text)
    return true
  }

  func popoverDidClose(_ notification: Notification) {
    if Self.current === self { Self.current = nil }
  }
}

private struct CommentEditor: View {
  let title: String
  @State var text: String
  let save: (String) -> Void
  let cancel: () -> Void
  let remove: (() -> Void)?
  @FocusState private var isFocused: Bool

  private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
      TextField("Comment for the agent", text: $text, axis: .vertical)
        .lineLimit(3...10)
        .textFieldStyle(.roundedBorder)
        .focused($isFocused)
        .onSubmit { if !isEmpty { save(text) } }
      HStack {
        if let remove { Button("Remove", role: .destructive, action: remove) }
        Spacer()
        Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
        Button(remove == nil ? "Add to Message" : "Save") { save(text) }
          .keyboardShortcut(.return, modifiers: .command)
          .buttonStyle(.borderedProminent)
          .disabled(isEmpty)
      }
    }
    .padding(12)
    .frame(width: 340)
    .onAppear { isFocused = true }
  }
}
