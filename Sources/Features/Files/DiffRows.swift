import Foundation
import O2Core

/// A changed file with what is needed to draw it.
nonisolated struct DiffFile: Sendable, Equatable {
  /// Both versions in full, read when unchanged lines are asked for.
  struct Contents: Sendable, Equatable {
    var new: [String]
    var tokens: [[Syntax.Token]]
  }

  var patch: PatchFile
  /// Syntax colours and changed words, by patch line.
  var tokens: [[Syntax.Token]] = []
  var words: [[Range<Int>]] = []
  var contents: Contents?
  /// Set while the patch is on its way, or why it did not come.
  var state = State.ready
  var additions = 0
  var deletions = 0

  enum State: Sendable, Equatable { case loading, ready, failed(String) }

  var path: String { patch.path }

  init(patch: PatchFile) {
    self.patch = patch
    additions = patch.additions
    deletions = patch.deletions
  }

  /// Colours the lines and finds the changed words. Both sides are read as their own text.
  static func painted(_ patch: PatchFile) -> DiffFile {
    var file = DiffFile(patch: patch)
    var tokens = [[Syntax.Token]](repeating: [], count: patch.lines.count)
    var words = [[Range<Int>]](repeating: [], count: patch.lines.count)
    if let language = Syntax.Language.of(path: patch.path) {
      for hunk in patch.hunks {
        var old = Syntax.State()
        var new = Syntax.State()
        for index in hunk.lines {
          let line = patch.lines[index]
          switch line.change {
          case .context:
            _ = Syntax.tokens(line.text, language, state: &old)
            tokens[index] = Syntax.tokens(line.text, language, state: &new)
          case .delete: tokens[index] = Syntax.tokens(line.text, language, state: &old)
          case .add: tokens[index] = Syntax.tokens(line.text, language, state: &new)
          }
        }
      }
    }
    for (removed, added) in changeBlocks(patch) {
      for (old, new) in zip(removed, added) {
        let (a, b) = LineText.changedWords(patch.lines[old].text, patch.lines[new].text)
        words[old] = a
        words[new] = b
      }
    }
    file.tokens = tokens
    file.words = words
    return file
  }

  /// Runs of removed lines and the added lines that replace them.
  static func changeBlocks(_ patch: PatchFile) -> [(removed: Range<Int>, added: Range<Int>)] {
    var blocks: [(Range<Int>, Range<Int>)] = []
    for hunk in patch.hunks {
      var index = hunk.lines.lowerBound
      while index < hunk.lines.upperBound {
        let start = index
        while index < hunk.lines.upperBound, patch.lines[index].change == .delete { index += 1 }
        let middle = index
        while index < hunk.lines.upperBound, patch.lines[index].change == .add { index += 1 }
        if index > start { blocks.append((start..<middle, middle..<index)) } else { index += 1 }
      }
    }
    return blocks
  }
}

/// How much of an unchanged stretch has been unfolded, from each end.
nonisolated struct Reveal: Sendable, Equatable {
  var top = 0
  var bottom = 0
  static let step = 20
}

/// A line of a diff as it is drawn.
nonisolated struct DiffCell: Sendable, Equatable {
  var line: PatchLine
  var tokens: [Syntax.Token] = []
  var words: [Range<Int>] = []
  /// Its place among the file's lines. Unfolded lines have none.
  var index: Int?
}

/// Where a comment sits: under a line of one side.
nonisolated struct LineAnchor: Sendable, Hashable {
  var path: String
  var isOld: Bool
  var line: Int
}

nonisolated struct DiffRow: Sendable, Equatable {
  enum Kind: Sendable, Equatable {
    case file
    case note(String, retry: Bool)
    /// A changed picture, as it is now.
    case image
    /// Unchanged lines that can be unfolded. The count is unknown past the last change until the file is read.
    case gap(Int, hidden: Int?, context: String)
    case hunk(String)
    case line
    /// A comment already attached to the message.
    case comment(String)
  }

  var kind: Kind
  var file: Int
  /// Unified rows use `left` alone. Split rows have the old side left and the new side right.
  var left: DiffCell?
  var right: DiffCell?

  struct Options: Sendable {
    var split = false
    var canExpand = false
    /// The comparison ends at the working tree, the one version of a picture that can be read.
    var showsPictures = false
  }

  /// The rows below one file's header.
  static func rows(of file: DiffFile, at number: Int, reveals: [Int: Reveal], comments: [LineAnchor: [String]], options: Options) -> [DiffRow] {
    var rows: [DiffRow] = []
    let patch = file.patch
    func note(_ text: String, retry: Bool = false) { rows.append(DiffRow(kind: .note(text, retry: retry), file: number)) }

    switch file.state {
    case .loading:
      note("Loading…")
      return rows
    case .failed(let message):
      note(message, retry: true)
      return rows
    case .ready: break
    }
    if patch.isBinary {
      if options.showsPictures, patch.change != .deleted, FileDocument.imageExtensions.contains((patch.path as NSString).pathExtension.lowercased()) {
        rows.append(DiffRow(kind: .image, file: number))
        return rows
      }
      note("Binary file")
      return rows
    }
    if patch.hunks.isEmpty {
      if patch.isTruncated { note("Too large to show") }
      else if patch.change == .renamed { note("Renamed without changes") }
      else if patch.change == .added || patch.change == .deleted { note("Empty file") }
      else { note("No changes to show") }
      return rows
    }

    func cell(_ index: Int) -> DiffCell {
      DiffCell(line: patch.lines[index], tokens: file.tokens[safe: index] ?? [], words: file.words[safe: index] ?? [], index: index)
    }
    func append(_ left: DiffCell?, _ right: DiffCell?) {
      rows.append(DiffRow(kind: .line, file: number, left: left, right: right))
      guard !comments.isEmpty else { return }
      var shown: [String] = []
      for cell in [left, right].compactMap({ $0 }) {
        if let line = cell.line.new { shown += comments[LineAnchor(path: patch.path, isOld: false, line: line)] ?? [] }
        if cell.line.change == .delete, let line = cell.line.old { shown += comments[LineAnchor(path: patch.path, isOld: true, line: line)] ?? [] }
      }
      for id in shown { rows.append(DiffRow(kind: .comment(id), file: number)) }
    }
    func unchanged(_ range: Range<Int>, offset: Int) {
      guard let contents = file.contents else { return }
      for new in range where new >= 1 && new <= contents.new.count {
        let line = PatchLine(change: .context, oldAt: new - offset, newAt: new, text: contents.new[new - 1])
        let cell = DiffCell(line: line, tokens: contents.tokens[safe: new - 1] ?? [])
        append(cell, options.split ? cell : nil)
      }
    }
    /// The unchanged lines `start..<end` of the new side, before hunk `gap`.
    func stretch(_ gap: Int, from start: Int, to end: Int, offset: Int, context: String) {
      let hidden = end - start
      guard hidden > 0 else { return }
      let reveal = reveals[gap] ?? Reveal()
      // Without the file's text there is nothing to unfold yet.
      let top = file.contents == nil ? 0 : min(reveal.top, hidden)
      let bottom = file.contents == nil ? 0 : min(reveal.bottom, hidden - top)
      unchanged(start..<(start + top), offset: offset)
      if hidden - top - bottom > 0 {
        rows.append(DiffRow(kind: .gap(gap, hidden: hidden - top - bottom, context: context), file: number))
      }
      unchanged((end - bottom)..<end, offset: offset)
    }

    let canExpand = options.canExpand && patch.change != .added && patch.change != .deleted
    var nextNew = 1
    var offset = 0
    for (number_, hunk) in patch.hunks.enumerated() {
      guard let first = hunk.lines.first.map({ patch.lines[$0] }), let last = hunk.lines.last.map({ patch.lines[$0] }) else { continue }
      if canExpand {
        stretch(number_, from: nextNew, to: first.newAt, offset: first.newAt - first.oldAt, context: hunk.context)
      } else if patch.change == .modified || patch.change == .renamed {
        rows.append(DiffRow(kind: .hunk(hunk.header), file: number))
      }
      nextNew = last.newAt + (last.change == .delete ? 0 : 1)
      offset = nextNew - (last.oldAt + (last.change == .add ? 0 : 1))

      var index = hunk.lines.lowerBound
      while index < hunk.lines.upperBound {
        if !options.split {
          append(cell(index), nil)
          index += 1
        } else if patch.lines[index].change == .context {
          append(cell(index), cell(index))
          index += 1
        } else {
          let start = index
          while index < hunk.lines.upperBound, patch.lines[index].change == .delete { index += 1 }
          let middle = index
          while index < hunk.lines.upperBound, patch.lines[index].change == .add { index += 1 }
          for i in 0..<max(middle - start, index - middle) {
            append(i < middle - start ? cell(start + i) : nil, i < index - middle ? cell(middle + i) : nil)
          }
        }
      }
    }

    if canExpand, !patch.isTruncated {
      let end = patch.hunks.count
      if let contents = file.contents {
        stretch(end, from: nextNew, to: contents.new.count + 1, offset: offset, context: "")
      } else if mayGoOn(patch) {
        rows.append(DiffRow(kind: .gap(end, hidden: nil, context: ""), file: number))
      }
    }
    if patch.isTruncated { note("The rest of this file is too large to show") }
    return rows
  }

  /// git gives three unchanged lines after a change. Fewer means the file ended there.
  private static func mayGoOn(_ patch: PatchFile) -> Bool {
    guard let hunk = patch.hunks.last else { return false }
    return patch.lines[hunk.lines].reversed().prefix { $0.change == .context }.count >= 3
  }
}
