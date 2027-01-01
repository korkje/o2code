import AppKit
import O2Core
import SwiftUI

package enum FilesFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.panelPreview[.file] = { panel, model in
      let place = model.destination
      return FileTabs.shared.isPreview(panel.id, at: place) ? { FileTabs.shared.keep(panel.id, at: place) } : nil
    }
    app.panel(.changes) { ChangesView(source: $0.value) }
    app.panel(.files) { _ in FilesView() }
    app.panel(.file) { FileViewer(value: $0.value) }
    app.overlay { ContentSearchSheet() }
    app.linkHandlers.append(openFileLink)
    app.fileLinkMenu = { url, model in
      guard let folder = model.folder, let target = FileLink.parse(url.relativeString, folder: folder), !target.path.isEmpty else { return [] }
      return FileMenu.items(FileMenu.actions(target.path, root: folder, line: target.line, model: model))
    }
    app.commands += commands
    addStudioSteps(&app)
  }

  /// Opens paths that messages link to. The files may be on another machine, so they open here.
  private static func openFileLink(_ url: URL, _ model: AppModel) -> Bool {
    guard let folder = model.folder, let target = FileLink.parse(url.relativeString, folder: folder) else { return false }
    let isFolder = target.path.isEmpty || url.relativeString.split(separator: "#").first?.hasSuffix("/") == true
    if isFolder {
      model.show(Panel(.files))
      if !target.path.isEmpty, !target.path.hasPrefix("/"), let server = model.server {
        let store = TreeStore.store(.init(server: server.id, root: folder))
        Task { await store.reveal(target.path, server.connection) }
      }
    } else {
      model.showFile(target.path, line: target.line)
    }
    return true
  }

  /// T3's ids and shortcuts (packages/shared/src/keybindings.ts). `diff.toggle` and `editor.openFavorite` are the window's own.
  private static var commands: [AppCommand] {
    [
      AppCommand("files.show", "Show Files", symbol: Panel.Kind.files.symbol, menu: .view, group: 2, isAvailable: { $0.folder != nil }) {
        $0.show(Panel(.files))
      },
      AppCommand(
        "projectSearch.toggle", "Search in Files…", symbol: "text.magnifyingglass", menu: .edit, group: 1, shortcut: .init("f", [.command, .shift]),
        isAvailable: { $0.folder != nil }
      ) { _ in ContentSearch.shared.isShown.toggle() },
    ]
  }

  private static func addStudioSteps(_ app: inout Extensions) {
    app.studioSteps["comment-save"] = { text, _, _ in
      if !CommentPopover.submit(text) { print("no comment box open") }
    }
    app.studioSteps["file-link"] = { href, _, model in
      if let url = URL(string: href) { model.open(link: url) } else { print("not a link: \(href)") }
    }
    app.studioSteps["search-files"] = { query, _, _ in
      ContentSearch.shared.query = query
      ContentSearch.shared.show()
    }
    app.studioSteps["search-close"] = { _, _, _ in ContentSearch.shared.isShown = false }
    app.studioSteps["diff-layout"] = { value, _, _ in
      DiffOptions.shared.split = value == "split"
      DiffOptions.shared.wrap = value != "nowrap"
    }
    // A pick in the repository menu, which a test run does not open.
    app.studioSteps["diff-repository"] = { name, _, _ in
      guard let store = ChangesStore.current else { return print("no changes open") }
      print("repositories:", store.repositories.map(\.name))
      store.setRepository(store.repositories.first { $0.name == name })
    }
    // A pick in the list of changed files, and the whitespace choice in a menu.
    app.studioSteps["diff-jump"] = { path, _, _ in ChangesStore.current?.jumpTo = path }
    app.studioSteps["diff-whitespace"] = { value, _, _ in DiffOptions.shared.ignoreWhitespace = value != "shown" }
    // The comment box on the nth row of the diff, which a pointer opens from beside the line.
    app.studioSteps["diff-comment"] = { row, window, _ in
      window.contentView?.first(DiffList.self)?.coordinator?.comment(at: Int(row) ?? 0)
    }
    app.studioSteps["diff-find"] = { _, window, _ in
      window.contentView?.first(DiffList.self)?.coordinator?.find(.showFindInterface)
    }
    app.studioSteps["files-scroll"] = { value, window, _ in
      guard let scroll = codeScroll(window), let y = Double(value) else { return print("nothing to scroll") }
      let end = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
      scroll.contentView.scroll(to: NSPoint(x: -scroll.contentView.contentInsets.left, y: min(y, end)))
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    // The Add to Message of a row's menu, which a test run does not open.
    // A click and a double click in the tree, which a test run does not make.
    app.studioSteps["files-glance"] = { path, _, model in model.showFile(path, preview: true) }
    app.studioSteps["files-keep"] = { path, _, model in model.showFile(path) }
    app.studioSteps["files-tabs"] = { label, _, model in
      let tabs = model.panels.open.map { FileTabs.shared.isPreview($0.id, at: model.destination) ? "(\($0.title))" : $0.title }
      print("[\(label)] tabs \(tabs), selected \(model.panels.selected?.title ?? "none")")
    }
    app.studioSteps["files-mention"] = { path, _, model in FileMenu.mention(path, in: model) }
    // Stands for coming back to the app, without bringing it to the front.
    app.studioSteps["files-focus"] = { _, _, _ in NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }
    // Stands for someone else changing the open file.
    app.studioSteps["files-disk"] = { line, _, model in
      guard let tab = model.panels.selected, tab.kind == .file, let root = model.folder, let connection = model.server?.connection else { return print("no file open") }
      let path = FileLink.split(tab.value).path
      do {
        let file = try await connection.readFile(root: root, path: path)
        try await connection.writeFile(root: root, path: path, text: file.text + line + "\n", revisions: nil)
      } catch { print(error) }
    }
    app.studioSteps["files-state"] = { label, window, model in
      let contexts = model.contexts.map { "\($0.kind) \($0.label) \($0.fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.serialized().prefix(90))" })" }
      let y = codeScroll(window).map { "scrolled to \(Int($0.contentView.bounds.minY)) of \(Int($0.documentView?.frame.height ?? 0))" } ?? "no code view"
      print("[\(label)] tab \(model.panels.selected?.id ?? "none") | \(y) | contexts \(contexts)")
    }
    // Opens `uncommitted` or a path and reports how long it took, and the longest the main thread was busy meanwhile.
    app.studioSteps["files-time"] = { value, window, model in
      let isDiff = value == "uncommitted"
      let clock = ContinuousClock()
      let start = clock.now
      if isDiff { model.show(Panel(.changes, value)) } else { model.showFile(value) }
      var last = start
      var stall = Duration.zero
      var size = 0
      var shown: Duration?
      // A file goes on being laid out after it shows; wait until its height holds still.
      var height: CGFloat = 0
      var still = start
      while clock.now - start < .seconds(30) {
        try? await Task.sleep(for: .milliseconds(4))
        window.displayIfNeeded()
        stall = max(stall, clock.now - last)
        last = clock.now
        let code = window.contentView?.first(CodeTextView.self)
        size = isDiff ? window.contentView?.first(DiffList.self)?.numberOfRows ?? 0 : code?.textStorage?.length ?? 0
        guard size > (isDiff ? 1000 : 100_000) else { continue }
        if shown == nil { shown = clock.now - start }
        if isDiff { break }
        if code?.frame.height != height {
          height = code?.frame.height ?? 0
          still = clock.now
        } else if clock.now - still > .milliseconds(500) {
          break
        }
      }
      let unit = isDiff ? "rows" : "characters"
      let ms = { (duration: Duration) in duration.formatted(.units(allowed: [.milliseconds])) }
      let settled = isDiff ? "" : ", height \(Int(height)) settled after \(ms(still - start))"
      print("[open \(value)] \(size) \(unit) after \(shown.map(ms) ?? "never")\(settled), longest stall \(ms(stall))")
    }
    app.studioSteps["files-measure"] = { label, window, _ in
      guard let scroll = codeScroll(window) else { return print("nothing to scroll") }
      print("[\(label)]", measureScroll(scroll))
    }
  }

  private static func codeScroll(_ window: NSWindow) -> NSScrollView? {
    window.contentView?.first(DiffList.self)?.enclosingScrollView ?? window.contentView?.first(CodeTextView.self)?.enclosingScrollView
  }

  /// Scrolls from top to bottom in steps and reports how long frames took to draw.
  private static func measureScroll(_ scroll: NSScrollView) -> String {
    guard let document = scroll.documentView else { return "no document" }
    let clock = ContinuousClock()
    var times: [Duration] = []
    let steps = 200
    let reach = max(0, document.frame.height - scroll.contentView.bounds.height)
    for step in 0..<steps {
      times.append(clock.measure {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: reach * Double(step) / Double(steps)))
        scroll.reflectScrolledClipView(scroll.contentView)
        scroll.window?.displayIfNeeded()
        CATransaction.flush()
      })
    }
    times.sort()
    return "height \(Int(document.frame.height)), scroll frame median \(times[steps / 2]), 95th \(times[steps * 95 / 100]), worst \(times[steps - 1])"
  }
}
