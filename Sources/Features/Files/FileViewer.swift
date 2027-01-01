import AppKit
import O2Core
import PDFKit
import SwiftUI
import T3Kit

/// One file in a tab: code, a rendered page, table or picture, film, sound or a PDF, with the project's tree beside it.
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
      let tree = TreeStore.Key(server: server.id, root: root)
      FileContent(document: .document(key), server: server, tree: .store(tree)).id(key)
    } else {
      ContentUnavailableView("No File", systemImage: "doc", description: Text("Pick a thread or a project to see its files."))
    }
  }
}

private struct FileContent: View {
  @Environment(AppModel.self) private var model
  let document: FileDocument
  let server: Server
  let tree: TreeStore

  @State private var control = EditorControl()
  /// A line asked for shows the source, whatever is chosen for rendered files.
  @State private var showsLine = false
  @State private var checkout = ""
  @State private var width = 400.0
  @State private var pageURL: URL?
  @State private var copied = false
  @AppStorage("fileWrap") private var wrap = true
  /// T3's choices, one per kind of file. Markdown starts rendered here, as Quick Look shows it.
  @AppStorage("fileRendersMarkdown") private var rendersMarkdown = true
  @AppStorage("fileRendersHTML") private var rendersHTML = true
  @AppStorage("fileRendersTable") private var rendersTable = true
  @AppStorage("fileRendersMermaid") private var rendersMermaid = true
  @AppStorage("fileExplorer") private var showsExplorer = true
  @AppStorage("fileExplorerWidth") private var explorerWidth = 200.0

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

  private enum Mode { case markdown, html, table(Character), mermaid }

  /// What the file can be shown as besides its source.
  private var mode: Mode? {
    guard case .text = document.content else { return nil }
    if document.isMarkdown { return .markdown }
    if ["html", "htm"].contains(document.fileExtension) { return .html }
    if let separator = Delimited.separator(path) { return .table(separator) }
    if ["mmd", "mermaid"].contains(document.fileExtension), model.openThread != nil, Extensions.app.codeViews["mermaid"] != nil { return .mermaid }
    return nil
  }

  private var rendersChosen: Bool {
    switch mode {
    case .markdown: rendersMarkdown
    case .html: rendersHTML
    case .table: rendersTable
    case .mermaid: rendersMermaid
    case nil: false
    }
  }

  private var isRendered: Bool { rendersChosen && !showsLine }

  private func render(_ value: Bool) {
    showsLine = false
    switch mode {
    case .markdown: rendersMarkdown = value
    case .html: rendersHTML = value
    case .table: rendersTable = value
    case .mermaid: rendersMermaid = value
    case nil: break
    }
  }

  /// Files outside the project have no place in its tree.
  private var isInProject: Bool { !path.hasPrefix("/") && !path.hasPrefix("~") }
  /// The tree stands beside the file where both still have room to be read.
  private var showsTree: Bool { showsExplorer && isInProject && width >= 300 }

  var body: some View {
    VStack(spacing: 0) {
      header
      banners
      Divider()
      HStack(spacing: 0) {
        content.frame(maxWidth: .infinity, maxHeight: .infinity)
        if showsTree {
          SideDivider(width: $explorerWidth, range: 130...max(130, width * 0.6))
          TreeContent(store: tree, server: server, opened: path)
            .frame(width: min(explorerWidth, max(130, width * 0.45)))
        }
      }
    }
    .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    .task(id: Request(checkout: checkout, activity: activity, connection: server.connection.map(ObjectIdentifier.init))) {
      await document.load(server)
    }
    .task(id: server.connection.map(ObjectIdentifier.init)) {
      try? await server.connection?.stream(GitStatus.method, GitStatus.request(folder: document.key.root)) { events in
        for event in events where event["local"] != nil { checkout = event["local"]!.serialized() }
      }
    }
    .onAppear { jump() }
    // A file changed here stays open when another is glanced at, as in T3.
    .onChange(of: document.isDirty) { if document.isDirty { FileTabs.shared.keep(Panel(.file, path).id, at: model.destination) } }
    // Edits made in other apps show on coming back.
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await document.load(server) }
    }
    .onChange(of: FileJumps.shared.lines[path]) { jump() }
    .onDisappear { document.flush() }
  }

  private func jump() {
    guard let line = FileJumps.shared.take(path) else { return }
    showsLine = true
    control.line = line
  }

  private var header: some View {
    HStack(spacing: 8) {
      Breadcrumbs(path: path, root: document.key.root, tree: tree, connection: server.connection, showTree: { showsExplorer = true }) { model.showFile($0, preview: true) }
      Spacer(minLength: 4)
      if document.isSaving {
        Text("Saving…").font(.callout).foregroundStyle(.secondary).fixedSize()
      } else if document.isDirty {
        Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.secondary).help("Not saved yet").accessibilityLabel("Not saved yet")
      }
      if let mode {
        let title = renderTitle(mode)
        button(title, symbol: isRendered ? "chevron.left.forwardslash.chevron.right" : renderSymbol(mode)) { render(!isRendered) }
      }
      if case .text = document.content, !document.isTruncated {
        button(copied ? "Copied" : "Copy Contents", symbol: copied ? "checkmark" : "doc.on.doc") {
          FileMenu.copy(document.storage.string)
          copied = true
          Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
          }
        }
      }
      openIn
      if isInProject {
        button(showsTree ? "Hide File Explorer" : "Show File Explorer", symbol: "sidebar.right") {
          showsExplorer = !showsTree
        }
        .disabled(width < 300)
      }
      Menu {
        Toggle("Wrap Lines", isOn: $wrap)
        Button("Reload") { Task { await document.load(server) } }
        Divider()
        FileActionMenu(actions: FileMenu.actions(path, root: document.key.root, model: model, open: false))
      } label: {
        Label("File Options", systemImage: "ellipsis").labelStyle(.iconOnly)
      }
      .menuIndicator(.hidden)
      .menuStyle(.button)
      .buttonStyle(.borderless)
      .fixedSize()
      .help("File Options")
    }
    .padding(.horizontal, 12).padding(.vertical, 6)
  }

  private func button(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
    Button(title, systemImage: symbol, action: action).labelStyle(.iconOnly).buttonStyle(.borderless).help(title)
  }

  private func renderTitle(_ mode: Mode) -> String {
    switch mode {
    case .markdown: isRendered ? "Show Markdown Source" : "Show Rendered Markdown"
    case .table: isRendered ? "Show Source" : "Show Table"
    case .mermaid: isRendered ? "Show Source" : "Show Diagram"
    case .html: isRendered ? "Show HTML Source" : "Show Rendered Page"
    }
  }

  private func renderSymbol(_ mode: Mode) -> String {
    if case .table = mode { "tablecells" } else { "eye" }
  }

  /// T3's Open in, with the editors of this Mac.
  @ViewBuilder private var openIn: some View {
    let editors = server.isThisMac ? server.editors.filter { $0 != "file-manager" } : []
    if let first = editors.first {
      let full = FileMenu.absolute(path, in: document.key.root)
      Menu {
        ForEach(editors, id: \.self) { editor in Button(Editors.name(editor)) { model.open(full, in: editor) } }
        Divider()
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: full)]) }
      } label: {
        Label("Open in \(Editors.name(first))", systemImage: "arrow.up.forward.app").labelStyle(.iconOnly)
      } primaryAction: {
        model.open(full, in: first)
      }
      .menuStyle(.button)
      .buttonStyle(.borderless)
      .fixedSize()
      .help("Open in \(Editors.name(first))")
    }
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
      banner("This file is too large to show whole. Only the beginning is shown, and it can’t be edited here.", symbol: "scissors") { EmptyView() }
    } else if document.isLarge {
      banner("This file is larger than 1 MB. It can’t be edited here.", symbol: "lock") { EmptyView() }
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
      if let mode, isRendered {
        rendered(mode)
      } else {
        editor
      }
    case .media(let url, let isFilm):
      if isFilm {
        MediaPlayer(url: url).accessibilityLabel(path)
      } else {
        VStack(spacing: 16) {
          Image(systemName: "waveform").font(.system(size: 40)).foregroundStyle(.secondary).accessibilityHidden(true)
          Text((path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
          MediaPlayer(url: url).frame(height: 44).accessibilityLabel(path)
        }
        .padding(20)
      }
    case .image(let image):
      VStack(spacing: 8) {
        Image(nsImage: image).resizable().scaledToFit()
          .frame(maxWidth: image.size.width, maxHeight: image.size.height)
          .accessibilityLabel(path)
        // A drawing has no pixels of its own to count.
        if let pixels = image.representations.first, pixels.pixelsWide > 0 {
          Text("\(pixels.pixelsWide) × \(pixels.pixelsHigh)").font(.caption).foregroundStyle(.secondary)
        }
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

  @ViewBuilder private func rendered(_ mode: Mode) -> some View {
    switch mode {
    case .markdown:
      MarkdownPreview(text: markdownText) { open($0) }
    case .html:
      if let pageURL {
        PagePreview(url: pageURL, version: document.version) { model.open(link: $0) }
      } else {
        ProgressView().controlSize(.small)
          .task(id: server.connection.map(ObjectIdentifier.init)) {
            if let connection = server.connection { pageURL = try? await document.url(server, connection) }
          }
      }
    case .table(let separator):
      DelimitedTable(table: .parse(markdownText, separator: separator))
    case .mermaid:
      if let thread = model.openThread, let item = Extensions.app.codeViews["mermaid"]?(markdownText, "file \(path) \(document.version)", thread) {
        ScrollView { item.view.frame(height: item.height).padding(12) }
      } else {
        editor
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
          Button("Open in \(Editors.name(editor))") { model.open(FileMenu.absolute(path, in: document.key.root), in: editor) }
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
