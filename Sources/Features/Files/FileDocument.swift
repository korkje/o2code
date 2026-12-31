import AppKit
import Observation
import O2Core
import PDFKit
import T3Kit

/// One open file. It holds the editor's text and saves it, and outlives the views that show it.
@Observable final class FileDocument {
  struct Key: Hashable {
    var server: String
    var root: String
    var path: String
  }

  enum Content {
    case loading
    case text
    case image(NSImage)
    case pdf(PDFDocument)
    case binary
    case failed(String)
  }

  private static var open: [Key: FileDocument] = [:]
  private static var recent: [Key] = []

  static func document(_ key: Key) -> FileDocument {
    let document = open[key] ?? FileDocument(key)
    open[key] = document
    recent.removeAll { $0 == key }
    recent.append(key)
    // Files with text still to be saved stay.
    while recent.count > 20, let old = recent.first(where: { open[$0]?.isSettled ?? true }) {
      recent.removeAll { $0 == old }
      open[old] = nil
    }
    return document
  }

  let key: Key
  private(set) var content = Content.loading
  /// The editor's text.
  @ObservationIgnored let storage = NSTextStorage()
  /// Grows when the text is replaced from outside the editor.
  private(set) var version = 0
  private(set) var isTruncated = false
  private(set) var isReadOnly = false
  private(set) var isDirty = false
  private(set) var isSaving = false
  /// The file on disk changed while the editor held changes of its own.
  private(set) var conflict: String?
  private(set) var saveProblem: String?

  /// The text on disk as far as this editor knows.
  @ObservationIgnored private var saved = ""
  /// Versions this editor sent without hearing whether they were written.
  @ObservationIgnored private var sent: [String] = []
  @ObservationIgnored private var connection: Connection?
  @ObservationIgnored private var wait: Task<Void, Never>?
  @ObservationIgnored private var write: Task<Void, Never>?

  private init(_ key: Key) { self.key = key }

  var isSettled: Bool { !isDirty && !isSaving && conflict == nil }
  /// Only files of the project can be written.
  var isEditable: Bool { !isTruncated && !isReadOnly && !key.path.hasPrefix("/") && !key.path.hasPrefix("~") }
  var lineBreak: String { saved.contains("\r\n") ? "\r\n" : "\n" }

  static let imageExtensions: Set = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "ico", "avif", "heic", "tif", "tiff", "icns"]
  var fileExtension: String { (key.path as NSString).pathExtension.lowercased() }
  var isImage: Bool { Self.imageExtensions.contains(fileExtension) }
  var isPDF: Bool { fileExtension == "pdf" }
  var isMarkdown: Bool { ["md", "markdown", "mdown", "mkd", "mdx"].contains(fileExtension) }

  // MARK: Reading

  /// Reads the file, or looks whether it changed since it was read.
  func load(_ server: Server) async {
    guard let connection = server.connection else { return }
    self.connection = connection
    if isImage || isPDF { return await loadData(server, connection) }
    let wasText: Bool
    if case .text = content { wasText = true } else { wasText = false }
    do {
      let file = try await connection.readFile(root: key.root, path: key.path)
      // A save of our own may be on its way; what was read could be from before it.
      guard !isSaving else { return }
      isTruncated = file.isTruncated
      isReadOnly = file.isReadOnly
      if !wasText {
        replace(file.text)
        content = .text
      } else if file.text != saved {
        if file.text == storage.string {
          saved = file.text
          isDirty = false
          conflict = nil
        } else if !isDirty {
          replace(file.text)
        } else if !sent.contains(FileRevision.of(file.text)) {
          conflict = file.text
        }
      }
    } catch {
      // Text already on screen stays when a later look fails.
      guard !wasText else { return }
      content = FileProblem.failure(error) == "binary_file" ? .binary : .failed(FileProblem.message(error))
    }
  }

  private func replace(_ text: String) {
    saved = text
    sent = []
    isDirty = false
    conflict = nil
    saveProblem = nil
    storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
    version += 1
  }

  /// Images and PDFs come whole from the server's file address, as reading them as text stops at 1 MB.
  private func loadData(_ server: Server, _ connection: Connection) async {
    do {
      let path = key.path.hasPrefix("/") ? key.path : "\(key.root)/\(key.path)"
      let reply = try await connection.call(
        "assets.createUrl", ["resource": ["_tag": "draft-workspace-file", "cwd": .string(key.root), "path": .string(path)]])
      guard let relative = reply["relativeUrl"]?.string, let url = URL(string: relative, relativeTo: server.session.server.base) else {
        content = .failed("The file could not be accessed or read. It may be missing or inaccessible.")
        return
      }
      let (data, response) = try await URLSession.shared.data(from: url)
      guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 300 else {
        content = .failed("The file could not be accessed or read. It may be missing or inaccessible.")
        return
      }
      if isPDF, let document = PDFDocument(data: data) {
        content = .pdf(document)
      } else if isImage, let image = NSImage(data: data) {
        content = .image(image)
      } else {
        content = .binary
      }
    } catch {
      content = .failed(FileProblem.message(error))
    }
  }

  // MARK: Saving

  /// Saves shortly after typing stops, as T3 does.
  func edited() {
    guard isEditable else { return }
    isDirty = true
    wait?.cancel()
    wait = Task {
      try? await Task.sleep(for: .milliseconds(500))
      if !Task.isCancelled { save() }
    }
  }

  /// Saves at once, as when the tab goes away.
  func flush() {
    wait?.cancel()
    if isDirty { save() }
  }

  /// One write at a time; what is typed meanwhile goes in the next.
  func save() {
    guard isDirty, conflict == nil, write == nil, let connection, isEditable else { return }
    let text = storage.string
    isSaving = true
    write = Task {
      var again = false
      do {
        try await connection.writeFile(root: key.root, path: key.path, text: text, revisions: [FileRevision.of(saved)] + sent)
        saved = text
        sent = []
        saveProblem = nil
        isDirty = storage.string != text
        again = isDirty
      } catch {
        if FileProblem.failure(error) == "changed_on_disk" {
          let disk = try? await connection.readFile(root: key.root, path: key.path)
          conflict = disk?.text ?? ""
        } else {
          sent.append(FileRevision.of(text))
          saveProblem = FileProblem.message(error)
        }
      }
      isSaving = false
      write = nil
      if again { save() }
    }
  }

  /// Writes the editor's text over what is on disk.
  func keepMine() {
    guard let connection else { return }
    let text = storage.string
    isSaving = true
    Task {
      do {
        try await connection.writeFile(root: key.root, path: key.path, text: text, revisions: nil)
        saved = text
        sent = []
        conflict = nil
        saveProblem = nil
        isDirty = storage.string != text
      } catch {
        saveProblem = FileProblem.message(error)
      }
      isSaving = false
      save()
    }
  }

  func takeTheirs() {
    guard let conflict else { return }
    wait?.cancel()
    replace(conflict)
  }
}
