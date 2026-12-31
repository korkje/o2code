import AppKit
import O2Core
import PDFKit
import SwiftUI
import T3Kit

/// One file in a tab: code, Markdown, an image or a PDF.
struct FileViewer: View {
  @Environment(AppModel.self) private var model
  /// The tab's value: a path, perhaps ending in `:line`.
  let value: String

  var body: some View {
    let target = FileLink.split(value)
    if let line = target.line {
      // One tab per file, whatever line it was asked for.
      Color.clear.onAppear {
        model.close(Panel(.file, value))
        model.showFile(target.path, line: line)
      }
    } else if let server = model.server, let root = model.folder {
      let key = FileDocument.Key(server: server.id, root: root, path: target.path)
      FileContent(document: .document(key), server: server).id(key)
    } else {
      ContentUnavailableView("No File", systemImage: "doc", description: Text("Pick a thread or a project to see its files."))
    }
  }
}

private struct FileContent: View {
  @Environment(AppModel.self) private var model
  let document: FileDocument
  let server: Server

  @State private var control = EditorControl()
  @State private var showsSource = false
  @State private var checkout = ""
  @AppStorage("fileWrap") private var wrap = true

  private var path: String { document.key.path }

  /// Grows when the agent finishes changing something.
  private var activity: Int {
    model.openThread?.detail.entries.count { entry in
      switch entry.content {
      case .fileChange, .command, .checkpoint: !entry.isRunning
      default: false
      }
    } ?? 0
  }

  private struct Request: Hashable {
    var checkout: String
    var activity: Int
    var connection: ObjectIdentifier?
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      banners
      Divider()
      content.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .task(id: Request(checkout: checkout, activity: activity, connection: server.connection.map(ObjectIdentifier.init))) {
      await document.load(server)
    }
    .task(id: server.connection.map(ObjectIdentifier.init)) {
      try? await server.connection?.stream(GitStatus.method, GitStatus.request(folder: document.key.root)) { events in
        for event in events where event["local"] != nil { checkout = event["local"]!.serialized() }
      }
    }
    .onAppear { jump() }
    // Edits made in other apps show on coming back.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await document.load(server) }
    }
    .onChange(of: FileJumps.shared.lines[path]) { jump() }
    .onDisappear { document.flush() }
  }

  private func jump() {
    guard let line = FileJumps.shared.take(path) else { return }
    showsSource = true
    control.line = line
  }

  private var header: some View {
    HStack(spacing: 8) {
      // The folders in front give way first; the name stays.
      HStack(spacing: 3) {
        if let slash = path.lastIndex(of: "/") {
          Text(path[...slash]).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
        }
        Text(path.split(separator: "/").last.map(String.init) ?? path).fontWeight(.medium).lineLimit(1).layoutPriority(1)
      }
      .help(FileMenu.absolute(path, in: document.key.root))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(path)
      Spacer(minLength: 4)
      if document.isSaving {
        Text("Saving…").font(.callout).foregroundStyle(.secondary).fixedSize()
      } else if document.isDirty {
        Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.secondary).help("Not saved yet").accessibilityLabel("Not saved yet")
      }
      if document.isMarkdown, case .text = document.content {
        Picker("View", selection: $showsSource) {
          Text("Preview").tag(false)
          Text("Source").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
      }
      Menu {
        Toggle("Wrap Lines", isOn: $wrap)
        Button("Reload") { Task { await document.load(server) } }
        Divider()
        FileActionMenu(actions: FileMenu.actions(path, root: document.key.root, model: model, open: false))
      } label: {
        Label("File Options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
      }
      .menuIndicator(.hidden)
      .menuStyle(.button)
      .buttonStyle(.borderless)
      .fixedSize()
      .help("File Options")
    }
    .padding(.horizontal, 12).padding(.vertical, 6)
  }

  @ViewBuilder private var banners: some View {
    if document.conflict != nil {
      banner("The file changed on disk while you were editing. Saving replaces that change.", symbol: "exclamationmark.triangle.fill") {
        Button("Save") { document.keepMine() }
        Button("Load the File and Drop My Changes") { document.takeTheirs() }
      }
    } else if let problem = document.saveProblem {
      banner("Not saved. \(problem)", symbol: "exclamationmark.triangle.fill") { Button("Try Again") { document.save() } }
    }
    if document.isTruncated {
      banner("This file is larger than 1 MB. Only the beginning is shown, and it can’t be edited here.", symbol: "scissors") { EmptyView() }
    } else if case .text = document.content, !document.isEditable {
      banner(document.isReadOnly ? "This file is read-only." : "Files outside the project are read-only.", symbol: "lock") { EmptyView() }
    }
    if server.status != .online {
      banner(document.isDirty ? "Offline. Your changes are saved when the connection is back." : "Offline.", symbol: "wifi.slash") { EmptyView() }
    }
  }

  private func banner(_ text: String, symbol: String, @ViewBuilder buttons: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      // The line limit bounds the height asked for while the panel measures itself at no width, which would grow the window.
      Label(text, systemImage: symbol).font(.callout).foregroundStyle(.secondary).lineLimit(4).fixedSize(horizontal: false, vertical: true)
      ViewThatFits(in: .horizontal) {
        HStack { buttons() }
        VStack(alignment: .leading) { buttons() }
      }
      .controlSize(.small)
    }
    .padding(.horizontal, 12).padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private var content: some View {
    switch document.content {
    case .loading:
      if server.status == .online {
        ProgressView().controlSize(.small)
      } else {
        ContentUnavailableView("Not Connected", systemImage: "wifi.slash", description: Text("The file is read when the connection is back."))
      }
    case .text:
      if document.isMarkdown, !showsSource {
        MarkdownPreview(text: markdownText) { open($0) }
      } else {
        editor
      }
    case .image(let image):
      VStack(spacing: 8) {
        Image(nsImage: image).resizable().scaledToFit()
          .frame(maxWidth: image.size.width, maxHeight: image.size.height)
          .accessibilityLabel(path)
        Text("\(Int(image.representations.first?.pixelsWide ?? 0)) × \(Int(image.representations.first?.pixelsHigh ?? 0))")
          .font(.caption).foregroundStyle(.secondary)
      }
      .padding(16)
    case .pdf(let pdf):
      PDFPane(document: pdf)
    case .binary:
      unavailable("Binary File", symbol: "doc.zipper", text: "This file is binary and can’t be shown as text.")
    case .failed(let message):
      ContentUnavailableView {
        Label("Couldn’t Open the File", systemImage: "exclamationmark.triangle")
      } description: {
        Text(message)
      } actions: {
        Button("Try Again") { Task { await document.load(server) } }
      }
    }
  }

  private var markdownText: String {
    // Reading `version` makes the preview follow the file.
    _ = document.version
    let text = document.storage.string
    return text.utf16.count > 200_000 ? String(text.prefix(200_000)) : text
  }

  private func unavailable(_ title: String, symbol: String, text: String) -> some View {
    ContentUnavailableView {
      Label(title, systemImage: symbol)
    } description: {
      Text(text)
    } actions: {
      // Side by side they are wider than a narrow panel.
      VStack(spacing: 8) {
        if server.isThisMac, let editor = server.editors.first(where: { $0 != "file-manager" }) {
          Button("Open in \(FileMenu.editorName(editor))") { model.open(FileMenu.absolute(path, in: document.key.root), in: editor) }
        }
        if server.isThisMac {
          Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: FileMenu.absolute(path, in: document.key.root))])
          }
        }
      }
      .fixedSize()
    }
  }

  /// A link in a preview is relative to the file it stands in.
  private func open(_ url: URL) {
    if url.scheme == nil, let fragment = url.relativeString.split(separator: "#", omittingEmptySubsequences: false).first, !fragment.isEmpty {
      let folder = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
      let target = FileLink.split(String(fragment).removingPercentEncoding ?? String(fragment))
      model.showFile(FileLink.normalize(folder.isEmpty || target.path.hasPrefix("/") ? target.path : "\(folder)/\(target.path)"), line: target.line)
    } else {
      model.open(link: url)
    }
  }

  private var comments: [Int: (id: String, comment: ReviewComment)] {
    var found: [Int: (String, ReviewComment)] = [:]
    for context in model.contexts {
      guard let comment = ReviewComment(context), comment.sectionId == "file:\(path)" else { continue }
      found[comment.endIndex + 1] = (context.id, comment)
    }
    return found
  }

  private var editor: some View {
    let model = model
    let path = path
    let root = document.key.root
    return CodeEditor(
      document: document, control: control, wrap: wrap, comments: comments.mapValues(\.id),
      comment: { range, lines, view, rect in
        let draft = ReviewComment.file(path: path, lines: lines, from: range.lowerBound, to: range.upperBound, text: "")
        CommentPopover.show("\(path)  \(draft.rangeLabel)", at: rect, of: view) { text in
          model.attach(ReviewComment.file(path: path, lines: lines, from: range.lowerBound, to: range.upperBound, text: text).context())
        }
      },
      openComment: { id, view, rect in
        guard let context = model.contexts.first(where: { $0.id == id }), var comment = ReviewComment(context) else { return }
        CommentPopover.show(
          "\(path)  \(comment.rangeLabel)", text: comment.text, at: rect, of: view,
          save: { text in
            comment.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            comment.sectionTitle = comment.text.isEmpty ? "File excerpt" : "File comment"
            model.attach(comment.context(id: id))
          },
          remove: { model.contexts.removeAll { $0.id == id } })
      },
      menu: { line in FileMenu.items(FileMenu.actions(path, root: root, line: line, model: model, open: false)) })
  }
}

private struct PDFPane: NSViewRepresentable {
  let document: PDFDocument

  func makeNSView(context: Context) -> PDFView {
    let view = PDFView()
    view.autoScales = true
    view.backgroundColor = .clear
    return view
  }

  func updateNSView(_ view: PDFView, context: Context) {
    if view.document !== document { view.document = document }
  }
}
