import AppKit
import SwiftUI
import T3Kit

/// The path of an open file as T3's breadcrumbs: each part opens a list of what is in its folder.
struct Breadcrumbs: View {
  let path: String
  let root: String
  let tree: TreeStore
  let connection: Connection?
  let showTree: () -> Void
  /// Opens a file picked in a list, as a glance.
  let openFile: (String) -> Void

  struct Crumb: Identifiable, Equatable {
    var label: String
    var path: String
    var isFile: Bool
    var id: String { "\(isFile) \(path)" }
    /// The folder whose contents the crumb lists.
    var folder: String { isFile ? (path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "") : path }
  }

  /// T3's `fileBreadcrumbs`: the project, the folders and the file. A file outside the project has no project in front.
  static func crumbs(project: String, path: String) -> [Crumb] {
    let isOutside = path.hasPrefix("/") || path.hasPrefix("~")
    let parts = path.split(separator: "/").map(String.init)
    let prefix = path.hasPrefix("/") ? "/" : ""
    var crumbs = isOutside ? [] : [Crumb(label: project, path: "", isFile: false)]
    for (index, part) in parts.enumerated() {
      crumbs.append(Crumb(label: part, path: prefix + parts[0...index].joined(separator: "/"), isFile: index == parts.count - 1))
    }
    return crumbs
  }

  var body: some View {
    let project = (root as NSString).lastPathComponent
    let crumbs = Self.crumbs(project: project, path: path)
    // The front of a long path gives way; the name stays.
    ViewThatFits(in: .horizontal) {
      row(crumbs)
      if crumbs.count > 2 { row(Array(crumbs.suffix(2)), more: true) }
      if crumbs.count > 1 { row(Array(crumbs.suffix(1)), more: true) }
      Text(crumbs.last?.label ?? path).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .help(FileMenu.absolute(path, in: root))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(path)
    .task(id: path) {
      for crumb in crumbs where !crumb.path.hasPrefix("/") && tree.listed[crumb.folder] == nil { await tree.load(crumb.folder, connection) }
    }
  }

  private func row(_ crumbs: [Crumb], more: Bool = false) -> some View {
    HStack(spacing: 3) {
      if more {
        Text("…").foregroundStyle(.secondary)
        separator
      }
      ForEach(crumbs) { crumb in
        menu(crumb)
        if !crumb.isFile { separator }
      }
    }
    .fixedSize()
  }

  private var separator: some View {
    Image(systemName: "chevron.compact.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
  }

  private func menu(_ crumb: Crumb) -> some View {
    Menu {
      let entries = (tree.listed[crumb.folder] ?? []).sorted(by: TreeStore.order)
      ForEach(entries, id: \.path) { entry in
        Button(entry.name, systemImage: entry.isDirectory ? "folder" : "doc") {
          if entry.isDirectory {
            showTree()
            Task { await tree.reveal(entry.path, connection) }
          } else {
            openFile(entry.path)
          }
        }
      }
      if entries.isEmpty { Text(tree.listed[crumb.folder] == nil ? "Loading Folder…" : "Empty Folder") }
    } label: {
      Text(crumb.label).fontWeight(crumb.isFile ? .medium : .regular)
        .foregroundStyle(crumb.isFile ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)).lineLimit(1)
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    .accessibilityLabel(crumb.label)
  }
}

/// A divider that can be dragged, for a list that stands beside what it lists.
struct SideDivider: View {
  @Binding var width: Double
  let range: ClosedRange<Double>
  @State private var start: Double?

  var body: some View {
    Divider().overlay {
      Color.clear.frame(width: 9).contentShape(.rect)
        .pointerStyle(.columnResize)
        .gesture(
          DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
              let from = start ?? min(max(width, range.lowerBound), range.upperBound)
              start = from
              // The list is on the right, so dragging left makes it wider.
              width = min(max(from - value.translation.width, range.lowerBound), range.upperBound)
            }
            .onEnded { _ in start = nil })
    }
    .accessibilityHidden(true)
  }
}
