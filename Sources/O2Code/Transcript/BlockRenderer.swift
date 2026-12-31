import AppKit
import O2Core
import T3Kit

/// What a click inside the transcript does. Travels as a link, so the text view handles the
/// pointer, the keyboard and VoiceOver.
enum TranscriptAction {
  case toggle(String)
  case diff(turn: Int)

  var url: URL {
    var parts = URLComponents()
    parts.scheme = "o2"
    switch self {
    case .toggle(let id): parts.host = "toggle"; parts.queryItems = [.init(name: "id", value: id)]
    case .diff(let turn): parts.host = "diff"; parts.queryItems = [.init(name: "turn", value: "\(turn)")]
    }
    return parts.url!
  }

  init?(_ url: URL) {
    guard url.scheme == "o2", let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value else { return nil }
    switch url.host() {
    case "toggle": self = .toggle(value)
    case "diff": guard let turn = Int(value) else { return nil }; self = .diff(turn: turn)
    default: return nil
    }
  }
}

/// A stretch of the transcript with everything that decides how it looks. Equal pieces are not
/// drawn again. An answer is several pieces, so only its end is redrawn while it streams.
struct Piece: Equatable {
  enum Content: Equatable {
    case block(Block)
    case answer(String, isLast: Bool)
  }
  var id: String
  var content: Content
  /// The opened rows of a work block, with the output of the commands among them.
  var opened: [String: String] = [:]
  /// Set for blocks whose layout depends on the column.
  var width: Double?
}

struct BlockRenderer {
  private let size = 14.0
  private var secondary: [NSAttributedString.Key: Any] { [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor] }

  func render(_ piece: Piece) -> NSAttributedString {
    if case .answer(let text, let isLast) = piece.content {
      let out = Markdown(size: size).render(text)
      if isLast { out.append(gap) }
      return out
    }
    guard case .block(let block) = piece.content else { return NSAttributedString() }
    let out: NSMutableAttributedString
    switch block {
    case .user(let entry): out = user(entry, width: piece.width ?? 720)
    case .work(let id, let entries, let duration, let isRunning): out = work(id, entries, duration, isRunning, piece.opened)
    case .answer(let entry): out = Markdown(size: size).render(entry.content.text)
    case .plan(let entry): out = plan(entry)
    case .changes(_, let files, let turn): out = changes(files, turn)
    case .error(let entry): out = line(entry.content.text, symbol: "exclamationmark.triangle", color: .systemRed)
    case .notice(let entry): out = line(entry.content.text, symbol: "info.circle", color: .secondaryLabelColor)
    }
    out.append(gap)
    return out
  }

  /// Space to the next block.
  private var gap: NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = 10
    style.maximumLineHeight = 10
    return NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 8), .paragraphStyle: style])
  }

  // MARK: Messages

  private func user(_ entry: Entry, width: Double) -> NSMutableAttributedString {
    guard case .user(let text, let attachments) = entry.content else { return .init() }
    let font = NSFont.systemFont(ofSize: size)
    let shown = ([text] + attachments.map { "📎 \($0)" }).filter { !$0.isEmpty }.joined(separator: "\n")
    let style = NSMutableParagraphStyle()
    style.lineSpacing = 4
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
    let padding = 14.0
    let widest = width * 0.82 - 2 * padding
    let measured = (shown as NSString).boundingRect(
      with: NSSize(width: widest, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: attributes)
    // Text views break lines a hair earlier than measuring does.
    let bubble = min(ceil(measured.width) + 4, widest) + 2 * padding
    style.textBlocks = [
      RoundedBlock(
        fill: .tertiarySystemFill, radius: 16, padding: NSSize(width: padding, height: 10),
        margin: .init(top: 0, left: width - bubble, bottom: 6, right: 0))
    ]
    return NSMutableAttributedString(string: shown + "\n", attributes: attributes)
  }

  private func plan(_ entry: Entry) -> NSMutableAttributedString {
    let text = Markdown(size: size).render(entry.content.text)
    let box = RoundedBlock(fill: .quaternarySystemFill, radius: 14, padding: NSSize(width: 18, height: 14))
    text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
      guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
      style.textBlocks = [box] + style.textBlocks
      text.addAttribute(.paragraphStyle, value: style, range: range)
    }
    return text
  }

  private func line(_ text: String, symbol: String, color: NSColor) -> NSMutableAttributedString {
    let out = row(symbol: symbol, color: color)
    out.append(NSAttributedString(string: text + "\n", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: color, .paragraphStyle: rowStyle]))
    return out
  }

  // MARK: Work

  private static let shownWhileRunning = 6

  private func work(_ id: String, _ entries: [Entry], _ duration: TimeInterval?, _ isRunning: Bool, _ opened: [String: String]) -> NSMutableAttributedString {
    let out = NSMutableAttributedString()
    let isOpen = opened[id] != nil
    var shown = entries[...]
    if isRunning {
      if entries.count > Self.shownWhileRunning, !isOpen {
        let hidden = entries.count - Self.shownWhileRunning
        shown = entries.suffix(Self.shownWhileRunning)
        out.append(link("\(hidden) earlier steps", .toggle(id), chevron: "chevron.right"))
      }
    } else {
      let title = duration.map { "Worked for \(Transcript.format(duration: $0))" } ?? "\(entries.count) steps"
      out.append(link(title, .toggle(id), chevron: isOpen ? "chevron.down" : "chevron.right"))
      if !isOpen { return out }
    }
    for entry in shown { append(entry, opened, to: out) }
    return out
  }

  private func append(_ entry: Entry, _ opened: [String: String], to out: NSMutableAttributedString) {
    switch entry.content {
    case .command(let command, _, let code):
      let failed = entry.failed || (code ?? 0) != 0
      let first = command.split(whereSeparator: \.isNewline).first.map(String.init) ?? command
      out.append(step("terminal", first, isCode: true, failed: failed, isRunning: entry.isRunning, action: .toggle(entry.id)))
      if let output = opened[entry.id] {
        let text = [command == first ? nil : command, output.isEmpty ? "…" : output].compactMap { $0 }.joined(separator: "\n\n")
        out.append(box(String(text.suffix(20_000))))
      }
    case .fileChange(let files):
      let names = files.map { ($0.path as NSString).lastPathComponent }.joined(separator: ", ")
      let counts = files.reduce(into: (0, 0)) { $0.0 += $1.added; $0.1 += $1.removed }
      out.append(step("pencil", "Edited \(names)", failed: entry.failed, isRunning: entry.isRunning, counts: counts == (0, 0) ? nil : counts))
    case .search(let text): out.append(step("magnifyingglass", "Searched for \(text)", failed: entry.failed, isRunning: entry.isRunning))
    case .tool(let name, let detail):
      out.append(step("wrench.and.screwdriver", [name, detail].compactMap { $0 }.joined(separator: ": "), failed: entry.failed, isRunning: entry.isRunning))
    case .subagent(let prompt): out.append(step("person.2", "Asked a subagent: \(prompt)", failed: entry.failed, isRunning: entry.isRunning))
    case .steps(let steps):
      for item in steps {
        let symbol = ["completed": "checkmark.circle", "running": "circle.dotted"][item.state.rawValue] ?? "circle"
        out.append(step(symbol, item.text, failed: false, isRunning: false))
      }
    case .assistant(let text): out.append(Markdown(size: 13, color: .secondaryLabelColor).render(text))
    case .reasoning(let text): out.append(Markdown(size: 13, color: .tertiaryLabelColor).render(text))
    case .unknown(let type): out.append(step("questionmark.square.dashed", type.replacing("_", with: " ").capitalized, failed: false, isRunning: false))
    default: break
    }
  }

  private var rowStyle: NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.headIndent = 24
    style.tabStops = [NSTextTab(textAlignment: .left, location: 24)]
    style.paragraphSpacing = 7
    style.lineBreakMode = .byTruncatingTail
    return style
  }

  private func row(symbol: String, color: NSColor) -> NSMutableAttributedString {
    let out = NSMutableAttributedString(attributedString: Self.symbol(symbol, color: color))
    out.append(NSAttributedString(string: "\t"))
    out.addAttribute(.paragraphStyle, value: rowStyle, range: NSRange(location: 0, length: out.length))
    return out
  }

  private func step(
    _ symbol: String, _ text: String, isCode: Bool = false, failed: Bool, isRunning: Bool, counts: (Int, Int)? = nil, action: TranscriptAction? = nil
  ) -> NSAttributedString {
    let color: NSColor = failed ? .systemRed : isRunning ? .labelColor : .secondaryLabelColor
    let out = row(symbol: symbol, color: color)
    let one = text.split(whereSeparator: \.isNewline).joined(separator: " ")
    out.append(NSAttributedString(string: String(one.prefix(300)), attributes: [
      .font: isCode ? Markdown.code(size: size) : NSFont.systemFont(ofSize: 13), .foregroundColor: color,
    ]))
    if let counts { out.append(self.counts(counts.0, counts.1)) }
    out.append(NSAttributedString(string: "\n"))
    let all = NSRange(location: 0, length: out.length)
    out.addAttribute(.paragraphStyle, value: rowStyle, range: all)
    if let action { out.addAttribute(.link, value: action.url, range: NSRange(location: 0, length: out.length - 1)) }
    return out
  }

  private func link(_ title: String, _ action: TranscriptAction, chevron: String) -> NSAttributedString {
    let out = NSMutableAttributedString(string: title + "  ", attributes: secondary)
    out.append(Self.symbol(chevron, color: .tertiaryLabelColor, size: 10))
    out.addAttribute(.link, value: action.url, range: NSRange(location: 0, length: out.length))
    out.append(NSAttributedString(string: "\n"))
    let style = NSMutableParagraphStyle()
    style.paragraphSpacing = 8
    out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
    return out
  }

  private func box(_ text: String) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.lineSpacing = 3
    style.textBlocks = [Markdown.codeBlock(indent: 24)]
    return NSAttributedString(string: text.trimmingCharacters(in: .newlines) + "\n", attributes: [
      .font: Markdown.code(size: size), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
    ])
  }

  private func counts(_ added: Int, _ removed: Int) -> NSAttributedString {
    let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    let out = NSMutableAttributedString(string: "  +\(added)", attributes: [.font: font, .foregroundColor: NSColor.systemGreen])
    out.append(NSAttributedString(string: " −\(removed)", attributes: [.font: font, .foregroundColor: NSColor.systemRed]))
    return out
  }

  // MARK: Changes

  private func changes(_ files: [Entry.File], _ turn: Int?) -> NSMutableAttributedString {
    let box = RoundedBlock(fill: .quaternarySystemFill, radius: 12, padding: NSSize(width: 14, height: 11), margin: .init(top: 2, left: 0, bottom: 6, right: 0))
    let style = NSMutableParagraphStyle()
    style.textBlocks = [box]
    style.paragraphSpacing = 6
    style.lineBreakMode = .byTruncatingMiddle
    let out = NSMutableAttributedString(
      string: files.count == 1 ? "1 changed file" : "\(files.count) changed files",
      attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor])
    out.append(counts(files.reduce(0) { $0 + $1.added }, files.reduce(0) { $0 + $1.removed }))
    if let turn {
      out.append(NSAttributedString(string: "    "))
      out.append(NSAttributedString(string: "Open Diff", attributes: [
        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.linkColor, .link: TranscriptAction.diff(turn: turn).url,
      ]))
    }
    out.append(NSAttributedString(string: "\n"))
    for file in files.prefix(12) {
      out.append(NSAttributedString(string: file.path, attributes: secondary))
      out.append(counts(file.added, file.removed))
      out.append(NSAttributedString(string: "\n"))
    }
    if files.count > 12 { out.append(NSAttributedString(string: "and \(files.count - 12) more\n", attributes: secondary)) }
    out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
    return out
  }

  // MARK: Symbols

  static func symbol(_ name: String, color: NSColor, size: Double = 13) -> NSAttributedString {
    let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(.init(hierarchicalColor: color))
    let attachment = NSTextAttachment()
    if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
      attachment.image = image
      let font = NSFont.systemFont(ofSize: 13)
      attachment.bounds = NSRect(x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
    }
    return NSAttributedString(attachment: attachment)
  }
}

extension Entry.Content {
  var text: String {
    switch self {
    case .user(let text, _), .assistant(let text), .reasoning(let text), .plan(let text), .notice(let text), .error(let text): text
    default: ""
    }
  }
}
