import O2Core
import SwiftUI
import T3Kit

/// The name of the open thread in the toolbar. As the title of a document it has a menu of what can be done with it.
struct ThreadTitle: View {
  @Environment(AppModel.self) private var model
  let thread: ThreadSummary
  @Environment(\.appearsActive) private var isActive
  @State private var isHovered = false

  var body: some View {
    let project = model.project(thread.projectRef)
    Menu {
      if let project, !project.isScratch { Button("New Thread in \(project.title)", systemImage: "square.and.pencil") { model.newThread(in: project.ref) } }
      if let parent = thread.parentId.flatMap({ model.server(thread.serverId)?.shell.threads[$0] }) {
        Button("Open “\(parent.title)”", systemImage: "arrow.turn.left.up") { model.destination = .thread(parent.ref) }
      }
      Divider()
      ThreadMenu(refs: [thread.ref])
    } label: {
      HStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 0) {
          Text(thread.title).font(.headline).foregroundStyle(isActive ? .primary : .secondary).lineLimit(1).truncationMode(.tail)
          if let project { Text(project.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
        }
        Image(systemName: "chevron.down").imageScale(.small).fontWeight(.semibold).foregroundStyle(.secondary).opacity(isHovered ? 1 : 0)
      }
      .padding(.horizontal, 6).contentShape(.rect)
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    .onHover { isHovered = $0 }
    .help(thread.title)
    .accessibilityLabel("\(thread.title), \(project?.title ?? "")")
  }
}
