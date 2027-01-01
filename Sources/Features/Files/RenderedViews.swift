import AVKit
import SwiftUI
import WebKit

/// T3's `parseDelimitedPreview` (packages/shared/src/delimitedPreview.ts), for the first rows of a CSV or TSV file.
nonisolated struct Delimited: Equatable, Sendable {
  var rows: [[String]]
  var isTruncated: Bool

  /// The separator a file's name stands for, or nil for a file that is not a table.
  static func separator(_ path: String) -> Character? {
    switch (path as NSString).pathExtension.lowercased() {
    case "csv": ","
    case "tsv": "\t"
    default: nil
    }
  }

  static func parse(_ text: String, separator: Character, maxRows: Int = 500, maxColumns: Int = 30) -> Delimited {
    var separator = separator
    var characters = Substring(text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text)
    characters = characters.drop { $0.isNewline }
    // Semicolons where the header has them and no comma, outside quotes.
    if separator == "," {
      var quoted = false
      var commas = 0
      var semicolons = 0
      for character in characters {
        if character == "\"" { quoted.toggle() }
        if quoted { continue }
        if character.isNewline { break }
        if character == "," { commas += 1 } else if character == ";" { semicolons += 1 }
      }
      if semicolons > commas { separator = ";" }
    }
    var rows: [[String]] = []
    var row: [String] = []
    var cell = ""
    var quoted = false
    var cut = false
    var hasRow = false
    func endCell() {
      if row.count < maxColumns { row.append(cell) } else { cut = true }
      cell = ""
    }
    var index = characters.startIndex
    while index < characters.endIndex {
      let character = characters[index]
      var next = characters.index(after: index)
      if quoted {
        if character == "\"" {
          if next < characters.endIndex, characters[next] == "\"" {
            cell.append("\"")
            next = characters.index(after: next)
          } else {
            quoted = false
          }
        } else {
          cell.append(character)
        }
      } else if character == "\"", cell.isEmpty {
        quoted = true
        hasRow = true
      } else if character == separator {
        endCell()
        hasRow = true
      } else if character.isNewline {
        endCell()
        rows.append(row)
        row = []
        hasRow = false
        if rows.count == maxRows { return Delimited(rows: rows, isTruncated: cut || next < characters.endIndex) }
      } else {
        cell.append(character)
        hasRow = true
      }
      index = next
    }
    if hasRow {
      endCell()
      rows.append(row)
    }
    return Delimited(rows: rows, isTruncated: cut || quoted)
  }
}

/// A CSV file as a table, its first row as the column names.
struct DelimitedTable: View {
  let table: Delimited

  private struct Line: Identifiable {
    var id: Int
    var cells: [String]
  }

  private struct Column: Identifiable {
    var id: Int
    var title: String
  }

  var body: some View {
    let width = table.rows.map(\.count).max() ?? 0
    let header = table.rows.first ?? []
    let titles = (0..<width).map { Column(id: $0, title: header.indices.contains($0) ? header[$0] : "") }
    let lines = table.rows.dropFirst().enumerated().map { Line(id: $0.offset, cells: $0.element) }
    VStack(spacing: 0) {
      if width == 0 {
        ContentUnavailableView("Empty File", systemImage: "tablecells")
      } else {
        Table(lines) {
          TableColumnForEach(titles) { column in
            TableColumn(column.title) { (line: Line) in
              Text(line.cells.indices.contains(column.id) ? line.cells[column.id] : "").lineLimit(1).textSelection(.enabled)
            }
            .width(min: 60, ideal: 110)
          }
        }
        if table.isTruncated {
          Text("Only the beginning of the table is shown.").font(.caption).foregroundStyle(.secondary).padding(6)
        }
      }
    }
  }
}

/// An HTML file as a page. It keeps no data, plays nothing by itself, and its links open as a person's do.
struct PagePreview: NSViewRepresentable {
  let url: URL
  /// Loads again when the file changed.
  let version: Int
  let open: (URL) -> Void

  final class Coordinator: NSObject, WKNavigationDelegate {
    var shown: String?
    var open: (URL) -> Void = { _ in }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
      guard action.navigationType == .linkActivated, let url = action.request.url, url.fragment == nil else { return .allow }
      open(url)
      return .cancel
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    let view = WKWebView(frame: .zero, configuration: configuration)
    view.navigationDelegate = context.coordinator
    return view
  }

  func updateNSView(_ view: WKWebView, context: Context) {
    context.coordinator.open = open
    let key = "\(url.absoluteString) \(version)"
    guard context.coordinator.shown != key else { return }
    context.coordinator.shown = key
    view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
  }
}

/// Film or sound with the system's controls. It waits for the person to press play.
struct MediaPlayer: NSViewRepresentable {
  let url: URL

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = .inline
    view.player = AVPlayer(url: url)
    return view
  }

  func updateNSView(_ view: AVPlayerView, context: Context) {}

  static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player?.pause() }
}
