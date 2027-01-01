import AppKit
import O2Core
import SwiftUI
import T3Kit

/// What can be done with a file or folder, the same in the tree, a diff, search and the viewer.
struct FileAction: Identifiable {
  var title: String
  var symbol: String
  var children: [FileAction] = []
  var run: () -> Void = {}
  var id: String { title }
}

enum FileMenu {
  /// `path` is relative to `root`, or absolute for a file outside it.
  static func absolute(_ path: String, in root: String) -> String {
    path.hasPrefix("/") || root.isEmpty ? path : "\(root.hasSuffix("/") ? String(root.dropLast()) : root)/\(path)"
  }

  static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  /// Adds the file to the end of the message being written, as T3's Add to chat does.
  static func mention(_ path: String, in model: AppModel) {
    let draft = model.draft
    let space = draft.isEmpty || draft.last?.isWhitespace == true ? "" : " "
    model.draft = draft + space + link(path) + " "
  }

  /// The text of a file mention, as T3's `serializeComposerFileLink` writes it.
  static func link(_ path: String) -> String {
    let name = path.split(whereSeparator: { "/\\".contains($0) }).last.map(String.init) ?? path
    let label = name.map { c in
      c == "[" ? "&#91;" : c == "]" ? "&#93;" : ("\\*_~&`<".contains(c) ? "\\" : "") + String(c)
    }.joined()
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*';,/:@=+$")
    let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    let rooted = path.firstMatch(of: /^(?:[a-zA-Z]:[\\\/]|[\\\/])/) != nil
    // Without `./` a bare word is not read as a file, and `name:` reads as a scheme.
    let looksLikeScheme = path.firstMatch(of: /^[a-zA-Z][a-zA-Z0-9+.\-]*:/) != nil
    let prefix = !rooted && (looksLikeScheme || !path.contains("/") && !path.contains(".")) ? "./" : ""
    return "[\(label)](\(prefix)\(encoded))"
  }

  /// The file itself on the clipboard, as Finder copies it.
  static func copyFile(_ full: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([URL(filePath: full) as NSURL])
  }

  static func actions(_ path: String, root: String, line: Int? = nil, isDirectory: Bool = false, model: AppModel, open: Bool = true) -> [FileAction] {
    let full = absolute(path, in: root)
    let server = model.server
    var actions: [FileAction] = []
    if open, !isDirectory {
      actions.append(FileAction(title: "Open", symbol: "doc.text") { model.showFile(path, line: line, preview: true) })
      actions.append(FileAction(title: "Open in New Tab", symbol: "plus.square.on.square") { model.showFile(path, line: line) })
    }
    if server?.isThisMac == true, !isDirectory {
      actions.append(FileAction(title: "Copy File", symbol: "doc.on.clipboard") { copyFile(full) })
    }
    if !isDirectory, let server {
      actions.append(FileAction(title: "Save a Copy…", symbol: "square.and.arrow.down") { FileSaving.saveCopy(path, root: root, server: server) })
    }
    actions.append(FileAction(title: "Copy Path", symbol: "doc.on.doc") { copy(full) })
    if full != path { actions.append(FileAction(title: "Copy Relative Path", symbol: "doc.on.doc") { copy(path) }) }
    let editors = server?.editors.filter { $0 != "file-manager" } ?? []
    if !editors.isEmpty, server?.isThisMac == true {
      let children = editors.map { editor in
        FileAction(title: Editors.name(editor), symbol: "arrow.up.forward.app") { model.open(full, in: editor, line: line) }
      }
      actions.append(FileAction(title: "Open in Editor", symbol: "arrow.up.forward.app", children: children))
    }
    if server?.isThisMac == true {
      actions.append(FileAction(title: "Reveal in Finder", symbol: "folder") {
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: full)])
      })
    }
    actions.append(FileAction(title: "Copy Mention", symbol: "at") { copy(link(path)) })
    actions.append(FileAction(title: "Add to Message", symbol: "text.badge.plus") { mention(path, in: model) })
    return actions
  }

  static func items(_ actions: [FileAction]) -> [NSMenuItem] {
    actions.map { action in
      if action.children.isEmpty { return actionItem(action.title, action.run) }
      let item = NSMenuItem(title: action.title, action: nil, keyEquivalent: "")
      let menu = NSMenu()
      items(action.children).forEach(menu.addItem)
      item.submenu = menu
      return item
    }
  }
}

/// The same actions for a SwiftUI menu.
struct FileActionMenu: View {
  let actions: [FileAction]

  var body: some View {
    ForEach(actions) { action in
      if action.children.isEmpty {
        Button(action.title, systemImage: action.symbol, action: action.run)
      } else {
        Menu(action.title) { ForEach(action.children) { child in Button(child.title, action: child.run) } }
      }
    }
  }
}

extension AppModel {
  /// Opens a file in a tab, at a line when one is given. A `preview` tab is replaced by the next one.
  func showFile(_ path: String, line: Int? = nil, preview: Bool = false) {
    let name = path.split(separator: "/").last.map(String.init) ?? path
    if let line { FileJumps.shared.ask(path, line: line) }
    FileTabs.shared.open(Panel(.file, path, title: name), preview: preview, in: self)
  }
}

/// The line a file should scroll to when its tab shows. A tab is one path, whatever the line.
@Observable final class FileJumps {
  static let shared = FileJumps()
  private(set) var lines: [String: Int] = [:]

  func ask(_ path: String, line: Int) { lines[path] = line }

  func take(_ path: String) -> Int? {
    lines.removeValue(forKey: path)
  }
}
