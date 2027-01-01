import AppKit
import Observation
import O2Core
import SwiftUI
import T3Kit

/// Search in the contents of a project's files (T3's ⇧⌘F).
@Observable final class ContentSearch {
  static let shared = ContentSearch()

  var isShown = false
  var query = ""
  var caseSensitive = false
  var wholeWord = false
  var regex = false

  enum Phase: Equatable { case idle, searching, done, failed(String) }

  private(set) var phase = Phase.idle
  private(set) var matches: [ContentMatch] = []
  private(set) var isTruncated = false
  private(set) var regexProblem: String?
  var selected: ContentMatch.ID?
  /// Where the shown results came from.
  private(set) var root = ""

  func show() { isShown = true }

  struct Request: Hashable {
    var query: String
    var caseSensitive: Bool
    var wholeWord: Bool
    var regex: Bool
    var root: String?
  }

  func run(_ request: Request, _ connection: Connection?) async {
    guard let root = request.root, !request.query.isEmpty else {
      clear()
      return
    }
    if root != self.root { clear() }
    phase = .searching
    do {
      let result = try await (connection ?? { throw ConnectionError.closed("not connected") }()).searchContents(
        root: root, query: String(request.query.prefix(256)), caseSensitive: request.caseSensitive, wholeWord: request.wholeWord, regex: request.regex)
      guard !Task.isCancelled else { return }
      self.root = root
      matches = result.matches
      isTruncated = result.truncated
      regexProblem = result.regexProblem
      selected = result.matches.first?.id
      phase = .done
    } catch {
      guard !Task.isCancelled else { return }
      matches = []
      phase = .failed(error.localizedDescription)
    }
  }

  private func clear() {
    matches = []
    selected = nil
    isTruncated = false
    regexProblem = nil
    phase = .idle
    root = ""
  }

  /// Matches by file, in the order files first appear.
  nonisolated static func grouped(_ matches: [ContentMatch]) -> [(path: String, matches: [ContentMatch])] {
    var order: [String] = []
    var groups: [String: [ContentMatch]] = [:]
    for match in matches {
      if groups[match.path] == nil { order.append(match.path) }
      groups[match.path, default: []].append(match)
    }
    return order.map { ($0, groups[$0]!) }
  }

  /// The line cut into runs that match and runs that don't. Long lines start near the first match.
  nonisolated static func pieces(_ text: String, ranges: [Range<Int>], lead: Int = 40, limit: Int = 200) -> [(text: String, isMatch: Bool)] {
    let units = Array(text.utf16)
    var clamped: [Range<Int>] = []
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      let start = min(max(range.lowerBound, 0), units.count)
      let end = min(max(range.upperBound, start), units.count)
      if start == end { continue }
      if let last = clamped.last, start <= last.upperBound {
        clamped[clamped.count - 1] = last.lowerBound..<max(last.upperBound, end)
      } else {
        clamped.append(start..<end)
      }
    }
    var from = units.prefix { $0 == 32 || $0 == 9 }.count
    var cut = false
    if let first = clamped.first, first.lowerBound - from > lead {
      from = first.lowerBound - lead
      cut = true
    }
    let to = min(units.count, from + limit)
    func string(_ range: Range<Int>) -> String { String(decoding: units[range], as: UTF16.self) }
    var pieces: [(String, Bool)] = cut ? [("…", false)] : []
    var at = from
    for range in clamped where range.upperBound > at && range.lowerBound < to {
      let start = max(range.lowerBound, at)
      if start > at { pieces.append((string(at..<start), false)) }
      let end = min(range.upperBound, to)
      pieces.append((string(start..<end), true))
      at = end
    }
    if at < to { pieces.append((string(at..<to), false)) }
    return pieces
  }
}

/// The sheet with the search field and its results.
struct ContentSearchView: View {
  @Environment(AppModel.self) private var model
  @Bindable var search = ContentSearch.shared
  @FocusState private var isFocused: Bool

  private var project: String {
    let ref = model.selectedThread?.projectRef
    if let title = model.project(ref)?.title { return title }
    if case .newThread(let ref, _) = model.destination, let title = model.project(ref)?.title { return title }
    return "project"
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Search in \(project)", text: $search.query)
          .textFieldStyle(.plain)
          .font(.title3)
          .focused($isFocused)
          .onSubmit(openSelected)
          .onKeyPress(.downArrow) { move(1) }
          .onKeyPress(.upArrow) { move(-1) }
        option("Match Case", "textformat", $search.caseSensitive)
        option("Match Whole Word", "textformat.abc.dottedunderline", $search.wholeWord)
        option("Use Regular Expression", "asterisk", $search.regex)
      }
      .padding(12)
      Divider()
      results.frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      HStack {
        Text(status).font(.callout).foregroundStyle(.secondary)
        Spacer()
        Button("Done") { search.isShown = false }.keyboardShortcut(.cancelAction)
      }
      .padding(10)
    }
    .frame(width: 620, height: 440)
    .onAppear { isFocused = true }
    .task(
      id: ContentSearch.Request(
        query: search.query, caseSensitive: search.caseSensitive, wholeWord: search.wholeWord, regex: search.regex, root: model.folder)
    ) {
      // Wait for typing to pause.
      if !search.query.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
      if !Task.isCancelled {
        await search.run(
          .init(query: search.query, caseSensitive: search.caseSensitive, wholeWord: search.wholeWord, regex: search.regex, root: model.folder),
          model.server?.connection)
      }
    }
  }

  private func option(_ title: String, _ symbol: String, _ value: Binding<Bool>) -> some View {
    Toggle(title, systemImage: symbol, isOn: value).toggleStyle(.button).labelStyle(.iconOnly).help(title)
  }

  private var status: String {
    if model.folder == nil { return "Open a project to search its files." }
    switch search.phase {
    case .idle: return "Type to search across your project."
    case .searching: return "Searching…"
    case .failed(let message): return message
    case .done:
      if search.regexProblem != nil { return "Invalid regular expression" }
      if search.matches.isEmpty { return "No results found." }
      let files = Set(search.matches.map(\.path)).count
      let count = search.isTruncated ? "\(search.matches.count)+" : "\(search.matches.count)"
      return "\(count) \(search.matches.count == 1 ? "result" : "results") in \(files) \(files == 1 ? "file" : "files")"
    }
  }

  @ViewBuilder private var results: some View {
    if search.matches.isEmpty {
      if search.phase == .searching {
        ProgressView().controlSize(.small)
      } else {
        Color.clear
      }
    } else {
      ScrollViewReader { proxy in
        List(selection: $search.selected) {
          ForEach(ContentSearch.grouped(search.matches), id: \.path) { group in
            Section {
              ForEach(group.matches) { match in row(match) }
            } header: {
              header(group.path)
            }
          }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: ContentMatch.ID.self) { ids in
          if let match = search.matches.first(where: { ids.contains($0.id) }) {
            FileActionMenu(actions: FileMenu.actions(match.path, root: search.root, line: match.line, model: model))
          }
        } primaryAction: { ids in
          if let match = search.matches.first(where: { ids.contains($0.id) }) { open(match) }
        }
        .onChange(of: search.selected) { if let id = search.selected { proxy.scrollTo(id) } }
      }
    }
  }

  private func header(_ path: String) -> some View {
    let name = path.split(separator: "/").last.map(String.init) ?? path
    let folder = path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
    return HStack(spacing: 6) {
      Text(name).fontWeight(.semibold)
      Text(folder).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
    }
  }

  private func row(_ match: ContentMatch) -> some View {
    var line = AttributedString()
    for piece in ContentSearch.pieces(match.text, ranges: match.ranges) {
      var part = AttributedString(piece.text)
      if piece.isMatch {
        part.backgroundColor = Color(nsColor: .findHighlightColor)
        part.foregroundColor = .black
      }
      line += part
    }
    return HStack(spacing: 8) {
      Text("\(match.line)").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
      Text(line).lineLimit(1)
    }
    .font(.system(size: 12, design: .monospaced))
    .contentShape(.rect)
    .simultaneousGesture(TapGesture().onEnded { open(match) })
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Line \(match.line): \(match.text)")
    .accessibilityAction { open(match) }
  }

  private func move(_ step: Int) -> KeyPress.Result {
    let all = ContentSearch.grouped(search.matches).flatMap(\.matches)
    guard !all.isEmpty else { return .ignored }
    let now = all.firstIndex { $0.id == search.selected } ?? -1
    search.selected = all[min(max(now + step, 0), all.count - 1)].id
    return .handled
  }

  private func openSelected() {
    if let match = search.matches.first(where: { $0.id == search.selected }) { open(match) }
  }

  private func open(_ match: ContentMatch) {
    search.isShown = false
    model.showFile(match.path, line: match.line)
  }
}

/// Holds the sheet, so it can open over anything.
struct ContentSearchSheet: View {
  @Environment(AppModel.self) private var model
  @Bindable private var search = ContentSearch.shared

  var body: some View {
    Color.clear.sheet(isPresented: $search.isShown) { ContentSearchView().environment(model) }
  }
}
