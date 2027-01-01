import O2Core
import SwiftUI
import T3Kit

/// A new thread that was begun and not sent, above the others.
struct DraftRow: View {
  @Environment(AppModel.self) private var model
  @State private var isHovered = false
  let draft: UnsentDraft
  var number: Int?

  var body: some View {
    let project = model.project(draft.projectRef)
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 5) {
        ProjectBadge(picture: model.picture(of: project))
        Text(project?.title ?? "No project chosen").foregroundStyle(.secondary)
        Spacer(minLength: 4)
        if let number { JumpNumber(number: number) } else if isHovered {
          Button("Discard Draft", systemImage: "xmark") { model.discard(draft) }
            .labelStyle(.iconOnly).buttonStyle(RowActionStyle()).help("Discard draft")
            .frame(height: 14).padding(.trailing, -RowActionStyle.inset)
        } else {
          Label("Draft", systemImage: "pencil.line").labelStyle(TightLabelStyle()).foregroundStyle(.orange).frame(height: 14)
        }
      }
      .font(.subheadline)
      Text(draft.preview).fontWeight(.medium)
    }
    .lineLimit(1).padding(.vertical, 4).contentShape(.rect)
    .onHover { isHovered = $0 }
    .accessibilityElement(children: .combine).accessibilityLabel("Unsent draft, \(draft.preview), \(project?.title ?? "no project chosen")")
  }
}

/// A thread has words in its message box that were not sent.
struct DraftPen: View {
  var body: some View { Image(systemName: "pencil.line").imageScale(.small).foregroundStyle(.orange).help("Unsent draft").accessibilityLabel("Unsent draft") }
}

/// The key that opens this row.
struct JumpNumber: View {
  let number: Int
  var body: some View {
    Text("⌘\(number)").font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
      .padding(.horizontal, 5).frame(height: 16).background(.primary.opacity(0.1), in: .rect(cornerRadius: 4)).frame(height: 14)
  }
}
