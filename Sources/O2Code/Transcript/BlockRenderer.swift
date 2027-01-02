import AppKit
import O2Core
import T3Kit

/// A stretch of the transcript with everything that decides how it looks. Equal pieces are not
/// drawn again. An answer is several pieces, so only its end is redrawn while it streams.
struct Piece: Equatable {
  enum Content: Equatable {
    case block(Block)
    case answer(String, isLast: Bool)
    /// The steps of a running turn, one by one.
    case steps([Entry])
    /// The pictures it looked at.
    case looked([Entry])
    /// A quiet line across the middle that says what became of the thread.
    case divider(Words)
    /// Room for a view: its id and name.
    case inline(String, name: String)
  }

  /// The small line under a message, seen while the pointer is on the message.
  struct Footer: Equatable {
    var entryId: String
    var date: Date?
    var canEdit = false
    var forkRunId: String?
    var isAlwaysShown = false
    var isAnswer = false
    var changes: Changes?
    /// What became of a turn that did not end well.
    var status: String?
    var canReply = false
    /// Just copied, which the button tells for a moment.
    var isCopied = false
    var notes: [Note] = []
  }

  /// A word or two about a message, always seen.
  struct Note: Equatable {
    var symbol: String?
    var text: String
    var help: String?
    var isBad = false
  }

  /// A line about the thread, with the names in it found.
  struct Words: Equatable {
    var symbol: String
    var text: String
    var isBad = false
    /// What a click opens, and the words for it.
    var link: URL?
    var help: String?
  }

  struct Changes: Equatable {
    var turn: Int
    var files: Int
    var added: Int
    var removed: Int
  }

  var id: String
  var content: Content
  var footer: Footer?
  /// The pictures in it that have arrived.
  var pictures: [String: NSImage] = [:]
  /// The opened rows of a work block, with what the steps among them did.
  var opened: [String: String] = [:]
  /// Set for blocks whose layout depends on the column.
  var width: Double?
  /// The size of the text, before Make Text Bigger and Smaller 14.
  var size = 14.0
  /// Who sent a folded message, and the link to their thread.
  var sender: Sender?
  struct Sender: Equatable {
    var name: String
    var link: URL?
  }
  /// For a notice about the thread itself.
  var words: Words?
  /// Lines over a message: that the agent starts afresh, or who wrote it.
  var above: Words?
  var author: String?
  /// Set when what comes next belongs to it.
  var isFollowed = false
  /// How tall an inline view is.
  var height: Double?

  /// About how many characters of text it takes as long to lay out.
  var weight: Int {
    switch content {
    case .answer(let text, _): text.utf8.count + 50
    case .block(.user(let entry)): opened.isEmpty ? min(entry.content.text.utf8.count, entry.isFolded ? 0 : 1_200) + 200 : entry.content.text.utf8.count + 200
    case .block(.work(let stretch)): opened.isEmpty && stretch.fold != nil ? 100 : stretch.entries.count * 100
    case .steps(let entries): entries.count * 100
    case .looked: 1
    case .block(.plan(let entry)): entry.content.text.utf8.count + 200
    case .block(.changes(_, let files, _)): min(files.count, 13) * 60 + 60
    default: 200
    }
  }
}

struct BlockRenderer {
  var size = 14.0
  /// Where the thread works, which goes without saying in the paths of its files.
  var folder: String?
  /// Rows of work, and what else stands back.
  private var small: Double { size - 1 }
  private var secondary: [NSAttributedString.Key: Any] { [.font: NSFont.systemFont(ofSize: small), .foregroundColor: NSColor.secondaryLabelColor] }

  func render(_ piece: Piece) -> NSAttributedString {
    if case .answer(let text, let isLast) = piece.content {
      let out = Self.said(Markdown(size: size, pictures: piece.pictures).render(text))
      if let footer = piece.footer { out.append(self.footer(footer, alignment: .left)) }
      if isLast { out.append(gap) }
      return out
    }
    if case .divider(let words) = piece.content {
      let out = divider(words)
      out.append(gap)
      return out
    }
    if case .inline(let id, let name) = piece.content {
      let out = NSMutableAttributedString(attributedString: room(id, name, NSSize(width: piece.width ?? 400, height: piece.height ?? 100)))
      if let footer = piece.footer { out.append(self.footer(footer, alignment: .left)) }
      if !piece.isFollowed { out.append(gap) }
      return out
    }
    if case .steps(let entries) = piece.content {
      let out = NSMutableAttributedString()
      for entry in entries { append(entry, piece.opened, indent: 24, to: out) }
      out.append(gap)
      return out
    }
    if case .looked(let entries) = piece.content {
      let out = NSMutableAttributedString(attributedString: looked(entries, piece.pictures))
      out.append(gap)
      return out
    }
    guard case .block(let block) = piece.content else { return NSAttributedString() }
    let out: NSMutableAttributedString
    switch block {
    case .user(let entry): 
      let sender = piece.sender.map { ($0, isOpen: piece.opened[entry.id] != nil) }
      out = user(entry, width: piece.width ?? 720, pictures: piece.pictures, sender: sender, isOpen: piece.opened[entry.id] != nil, showsAllFiles: piece.opened["files:\(entry.id)"] != nil)
      if let author = piece.author { out.insert(name(author), at: 0) }
      if let above = piece.above {
        out.insert(gap, at: 0)
        out.insert(divider(above), at: 0)
      }
      if let footer = piece.footer { out.append(self.footer(footer, alignment: .right)) }
    case .work(let stretch): out = work(stretch, piece.opened, piece.pictures)
    // Both are views.
    case .live, .working: return NSAttributedString()
    case .answer(let entry): out = Markdown(size: size).render(entry.content.text)
    case .plan(let entry): out = plan(entry, isOpen: piece.opened[entry.id] != nil)
    case .changes(_, let files, let turn): out = changes(files, turn)
    case .visual(let entry): out = line(entry.visual?["htmlRender"]?["title"]?.string ?? "Something to look at in T3 Code", symbol: "photo", color: .secondaryLabelColor)
    case .error(let entry): out = line(entry.content.text, symbol: "exclamationmark.triangle", color: .systemRed)
    case .notice where piece.words != nil: out = divider(piece.words!)
    case .notice(let entry):
      out = line(entry.content.text, symbol: entry.isCompaction ? "arrow.down.right.and.arrow.up.left" : "info.circle", color: .secondaryLabelColor)
    case .resume:  // The message box has the button, as in T3.
      out = line("Stopped before it was done", symbol: "pause.circle", color: .secondaryLabelColor)
    }
    out.append(gap)
    return out
  }

  private func divider(_ words: Piece.Words) -> NSMutableAttributedString {
    let color = words.isBad ? NSColor.systemRed : .secondaryLabelColor
    let out = NSMutableAttributedString(attributedString: Self.symbol(words.symbol, color: color, size: 12))
    out.append(NSAttributedString(string: "\u{2002}" + words.text, attributes: [.foregroundColor: color]))
    if let link = words.link {
      out.addAttribute(.link, value: link, range: NSRange(location: 0, length: out.length))
      if let help = words.help { out.addAttribute(.toolTip, value: help, range: NSRange(location: 0, length: out.length)) }
      let chevron = NSMutableAttributedString(string: "\u{2002}")
      chevron.append(Self.symbol("chevron.right", color: .tertiaryLabelColor, size: 9))
      chevron.addAttribute(.link, value: link, range: NSRange(location: 0, length: chevron.length))
      out.append(chevron)
    }
    out.append(NSAttributedString(string: "\n"))
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.paragraphSpacingBefore = 2
    out.addAttributes([.font: NSFont.systemFont(ofSize: small), .paragraphStyle: style], range: NSRange(location: 0, length: out.length))
    return out
  }

  /// Who wrote a message, over its bubble.
  private func name(_ author: String) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.alignment = .right
    style.paragraphSpacing = 4
    return NSAttributedString(string: author + "\n", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style])
  }

  /// Empty room in the text, for the view that lies over it.
  private func room(_ id: String, _ name: String, _ size: NSSize) -> NSAttributedString {
    let attachment = NSTextAttachment()
    attachment.image = NSImage(size: size, flipped: false) { _ in true }
    attachment.image?.accessibilityDescription = name
    attachment.bounds = NSRect(origin: .zero, size: size)
    let out = NSMutableAttributedString(attachment: attachment)
    out.append(NSAttributedString(string: "\n"))
    let style = NSMutableParagraphStyle()
    style.paragraphSpacing = 8
    out.addAttributes([.inlineView: id, .paragraphStyle: style, .font: NSFont.systemFont(ofSize: self.size)], range: NSRange(location: 0, length: out.length))
    return out
  }

  /// Space to the next block.
  private var gap: NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = 10
    style.maximumLineHeight = 10
    return NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 8), .paragraphStyle: style])
  }

  private func footer(_ footer: Piece.Footer, alignment: NSTextAlignment) -> NSAttributedString {
    let out = NSMutableAttributedString()
    func icon(_ symbol: String, _ help: String, _ action: TranscriptAction) {
      let image = NSMutableAttributedString(attributedString: Self.symbol(symbol, color: .secondaryLabelColor, size: 12))
      image.addAttributes([.link: action.url, .toolTip: help], range: NSRange(location: 0, length: image.length))
      out.append(image)
      out.append(NSAttributedString(string: "\u{2003}"))
    }
    if let status = footer.status { out.append(NSAttributedString(string: status + "\u{2003}")) }
    icon(footer.isCopied ? "checkmark" : "doc.on.doc", footer.isCopied ? "Copied" : "Copy", .init(.copy, footer.entryId))
    if footer.canReply { icon("arrowshape.turn.up.left", "Reply to this answer", .init(.reply, footer.entryId)) }
    if footer.canEdit { icon("pencil", "Edit from here", .init(.edit, footer.entryId)) }
    if let run = footer.forkRunId { icon("arrow.triangle.branch", "Fork from here", .init(.fork, run)) }
    if footer.isAnswer {
      for action in Extensions.app.messageActions { icon(action.symbol, action.help, .init(.custom, "\(action.id) \(footer.entryId)")) }
    }
    if let changes = footer.changes {
      icon(
        "plus.forwardslash.minus", "\(changes.files == 1 ? "1 changed file" : "\(changes.files) changed files"), +\(changes.added) −\(changes.removed)",
        .init(.diff, "\(changes.turn)"))
    }
    if let date = footer.date {
      let isToday = Calendar.current.isDateInToday(date)
      out.append(NSAttributedString(
        string: date.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened), attributes: [.toolTip: date.formatted(date: .complete, time: .standard)]))
    }
    let coming = out.length
    for note in footer.notes {
      if out.length > 0 { out.append(NSAttributedString(string: "\u{2003}")) }
      let start = out.length
      let color = note.isBad ? NSColor.systemRed : .secondaryLabelColor
      if let symbol = note.symbol {
        out.append(Self.symbol(symbol, color: color, size: 11))
        out.append(NSAttributedString(string: " "))
      }
      out.append(NSAttributedString(string: note.text, attributes: [.foregroundColor: color]))
      if let help = note.help { out.addAttribute(.toolTip, value: help, range: NSRange(location: start, length: out.length - start)) }
    }
    out.append(NSAttributedString(string: "\n"))
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.paragraphSpacingBefore = 2
    let all = NSRange(location: 0, length: out.length)
    out.addAttributes([.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: style], range: all)
    out.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: coming))
    if !footer.isAlwaysShown { out.addAttribute(.shownWithPointerOn, value: footer.entryId, range: NSRange(location: 0, length: coming)) }
    return out
  }

  private func button(_ title: String, _ action: TranscriptAction, isMain: Bool = true) -> NSAttributedString {
    NSAttributedString(string: "\u{2003}" + title, attributes: [.font: NSFont.systemFont(ofSize: small, weight: isMain ? .semibold : .regular), .foregroundColor: isMain ? NSColor.linkColor : .secondaryLabelColor, .link: action.url])
  }

  // MARK: Messages

  /// Pictures stand above the bubble, to the right like it.
  private func attached(_ pictures: [(Entry.Attachment, NSImage)]) -> NSMutableAttributedString {
    let out = NSMutableAttributedString()
    for (attachment, image) in pictures {
      let drawn = Self.picture(image, name: attachment.name, within: NSSize(width: 260, height: 200))
      drawn.addAttribute(.link, value: TranscriptAction(.picture, "attachment:\(attachment.id)").url, range: NSRange(location: 0, length: drawn.length))
      if out.length > 0 { out.append(NSAttributedString(string: " ")) }
      out.append(drawn)
    }
    guard out.length > 0 else { return out }
    out.append(NSAttributedString(string: "\n"))
    let style = NSMutableParagraphStyle()
    style.alignment = .right
    style.paragraphSpacing = 6
    out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
    return out
  }

  static func picture(_ image: NSImage, name: String, within limit: NSSize) -> NSMutableAttributedString {
    let scale = min(1, limit.width / max(image.size.width, 1), limit.height / max(image.size.height, 1))
    let size = NSSize(width: ceil(image.size.width * scale), height: ceil(image.size.height * scale))
    let attachment = NSTextAttachment()
    attachment.image = NSImage(size: size, flipped: false) { frame in
      NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10).addClip()
      image.draw(in: frame)
      return true
    }
    attachment.image?.accessibilityDescription = name
    attachment.bounds = NSRect(origin: .zero, size: size)
    return NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
  }

  /// The line a message from another agent or a schedule is folded into.
  private func folded(_ entry: Entry, _ sender: Piece.Sender, isOpen: Bool, widest: Double) -> NSMutableAttributedString {
    let font = NSFont.systemFont(ofSize: small)
    func cut(_ text: String, to width: Double) -> String {
      func fits(_ text: String) -> Bool { (text as NSString).size(withAttributes: [.font: font]).width <= width }
      if fits(text) { return text }
      var (low, high) = (0, text.count)
      while low < high {
        let middle = (low + high + 1) / 2
        if fits(text.prefix(middle) + "…") { low = middle } else { high = middle - 1 }
      }
      return text.prefix(low).trimmingCharacters(in: .whitespaces) + "…"
    }
    let isScript = if case .workflow = entry.sender { true } else { false }
    let name = cut(sender.name, to: isScript ? widest - 60 : widest / 2)
    let room = widest - 68 - (name as NSString).size(withAttributes: [.font: font]).width
    let first = isScript ? "" : entry.content.text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? ""
    let plain = MessageText.render(String(first.prefix(400)), [:]).string.replacing("\t", with: " ").filter { !"\u{FFFC}\u{2009}\u{2060}".contains($0) }.trimmingCharacters(in: .whitespaces)
    let toggle = TranscriptAction(.toggle, entry.id).url
    let out = NSMutableAttributedString(attributedString: Self.symbol(isScript ? "point.3.connected.trianglepath.dotted" : entry.sender == .schedule ? "calendar.badge.clock" : "bubble.left.and.bubble.right", color: .secondaryLabelColor))
    out.append(NSAttributedString(string: "  "))
    out.addAttribute(.link, value: sender.link ?? toggle, range: NSRange(location: 0, length: out.length))
    var named: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.secondaryLabelColor, .link: sender.link ?? toggle]
    if sender.link != nil { named[.toolTip] = "Open \(sender.name)" }
    out.append(NSAttributedString(string: name, attributes: named))
    out.append(NSAttributedString(string: "  " + cut(plain, to: max(room, 40)) + "  ", attributes: [.foregroundColor: NSColor.labelColor, .link: toggle]))
    let chevron = NSMutableAttributedString(attributedString: Self.symbol(isOpen ? "chevron.up" : "chevron.down", color: .secondaryLabelColor, size: 10))
    chevron.addAttributes([.link: toggle, .toolTip: isOpen ? "Fold the message" : "Show the whole message"], range: NSRange(location: 0, length: chevron.length))
    out.append(chevron)
    out.addAttribute(.font, value: font, range: NSRange(location: 0, length: out.length))
    return out
  }

  private func user(
    _ entry: Entry, width: Double, pictures: [String: NSImage], sender: (Piece.Sender, isOpen: Bool)? = nil, isOpen: Bool, showsAllFiles: Bool
  ) -> NSMutableAttributedString {
    guard case .user(let text, let attachments) = entry.content else { return .init() }
    if let (sender, isOpen) = sender, !isOpen {
      return bubble(folded(entry, sender, isOpen: false, widest: width * 0.82 - 28), width: width, style: .init())
    }
    let font = NSFont.systemFont(ofSize: size)
    let seen = attachments.compactMap { attachment in pictures["attachment:\(attachment.id)"].map { (attachment, $0) } }
    let unseen = attachments.filter { attachment in !seen.contains { $0.0.id == attachment.id } }
    let out = attached(seen)
    out.append(files(unseen, of: entry, showsAll: showsAllFiles, width: width))
    guard !text.isEmpty || sender != nil else { return out }
    let style = NSMutableParagraphStyle()
    style.lineSpacing = 4
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
    let message = Self.said(MessageText.render(text, attributes) { kind, id, name in
      switch entry.references[id] {
      case .thread(let id): return TranscriptAction(.thread, id).url
      case .page(let page): return URL(string: page)
      case .file(let path): return path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap(URL.init)
      case .attachment, nil:
        let known = if case .attachment(let id) = entry.references[id] { id } else { String?.none }
        guard let file = attachments.first(where: { $0.id == known }) ?? attachments.first(where: { $0.name == name && $0.isImage == (kind == "image") }) else { return nil }
        if file.isImage, pictures["attachment:\(file.id)"] != nil { return TranscriptAction(.picture, "attachment:\(file.id)").url }
        return TranscriptAction(file.isPlayable ? .play : .attachment, file.id).url
      }
    })
    if let (sender, _) = sender {
      message.insert(NSAttributedString(string: "\n", attributes: attributes), at: 0)
      message.insert(folded(entry, sender, isOpen: true, widest: width * 0.82 - 28), at: 0)
    }
    if sender == nil { fold(message, entry, isOpen: isOpen, widest: width * 0.82 - 28, attributes) }
    let whole = bubble(message, width: width, style: style)
    if sender != nil, let spaced = (whole.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
      spaced.paragraphSpacing = 6
      whole.addAttribute(.paragraphStyle, value: spaced, range: (whole.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0)))
    }
    out.append(whole)
    return out
  }

  /// Attached files, each in a small box of its own above the message.
  private func files(_ files: [Entry.Attachment], of entry: Entry, showsAll: Bool, width: Double) -> NSAttributedString {
    let out = NSMutableAttributedString()
    let shown = showsAll || files.count <= 4 ? files : Array(files.prefix(3))
    for file in shown {
      let card = NSMutableAttributedString(attributedString: Self.symbol(Self.symbol(of: file), color: .secondaryLabelColor, size: 14))
      card.append(NSAttributedString(string: "\u{2002}" + file.name, attributes: [.font: NSFont.systemFont(ofSize: small), .foregroundColor: NSColor.labelColor]))
      let kind = (file.name as NSString).pathExtension.uppercased()
      let about = [kind, file.bytes.map { Int64($0).formatted(.byteCount(style: .file)) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
      card.append(NSAttributedString(string: "\u{2002}" + about, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
      card.addAttributes([.link: TranscriptAction(file.isPlayable ? .play : .attachment, file.id).url, .toolTip: file.isPlayable ? "Play \(file.name)" : "Look at \(file.name)"], range: NSRange(location: 0, length: card.length))
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingMiddle
      out.append(bubble(card, width: width, style: style, radius: 10, below: 6))
    }
    if files.count > 4 {
      let style = NSMutableParagraphStyle()
      style.alignment = .right
      style.paragraphSpacing = 6
      out.append(NSAttributedString(string: (showsAll ? "Show Fewer" : "Show \(files.count - shown.count) More") + "\n", attributes: [
        .font: NSFont.systemFont(ofSize: small, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
        .link: TranscriptAction(.toggle, "files:\(entry.id)").url,
      ]))
    }
    return out
  }

  private static func symbol(of file: Entry.Attachment) -> String {
    if file.mimeType.hasPrefix("audio/") { return "waveform" }
    if file.mimeType.hasPrefix("video/") { return "film" }
    if file.isImage { return "photo" }
    switch (file.name as NSString).pathExtension.lowercased() {
    case "zip", "gz", "tar", "tgz", "7z": return "doc.zipper"
    case "csv", "tsv", "xlsx", "xls", "numbers": return "tablecells"
    case "pdf": return "doc.richtext"
    default: return "doc.text"
    }
  }

  /// As in T3, a message twice as tall as the fold or more shows its beginning until it is opened.
  private func fold(_ message: NSMutableAttributedString, _ entry: Entry, isOpen: Bool, widest: Double, _ attributes: [NSAttributedString.Key: Any]) {
    let folded = 176.0
    func height(_ length: Int) -> Double {
      message.attributedSubstring(from: NSRange(location: 0, length: length))
        .boundingRect(with: NSSize(width: widest, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin).height
    }
    // Most messages are far too short, and measuring is not free.
    guard message.length > 300 || message.string.count(where: \.isNewline) > 12, height(min(message.length, 20_000)) >= 2 * folded else { return }
    if !isOpen {
      var (low, high) = (0, min(message.length, 4_000))
      while low < high {
        let middle = (low + high + 1) / 2
        if height(middle) <= folded { low = middle } else { high = middle - 1 }
      }
      let end = (message.string as NSString).rangeOfComposedCharacterSequence(at: low).location
      message.deleteCharacters(in: NSRange(location: end, length: message.length - end))
      while let last = message.string.last, last.isWhitespace { message.deleteCharacters(in: NSRange(location: message.length - String(last).utf16.count, length: String(last).utf16.count)) }
      message.append(NSAttributedString(string: "…", attributes: attributes))
    }
    var link = attributes
    link[.link] = TranscriptAction(.toggle, entry.id).url
    link[.foregroundColor] = NSColor.secondaryLabelColor
    link[.font] = NSFont.systemFont(ofSize: small, weight: .medium)
    message.append(NSAttributedString(string: "\n", attributes: attributes))
    message.append(NSAttributedString(string: isOpen ? "Show Less" : "Show Full Message", attributes: link))
  }

  /// A message in its bubble, to the right.
  private func bubble(_ message: NSMutableAttributedString, width: Double, style: NSMutableParagraphStyle, radius: Double = 16, below: Double = 4) -> NSMutableAttributedString {
    let padding = 14.0
    let widest = width * 0.82 - 2 * padding
    let measured = message.boundingRect(with: NSSize(width: widest, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin)
    // Text views break lines a hair earlier than measuring does.
    let bubble = min(ceil(measured.width) + 4, widest) + 2 * padding
    let box = RoundedBlock(
      fill: .tertiarySystemFill, radius: radius, padding: NSSize(width: padding, height: radius < 16 ? 7 : 10),
      margin: .init(top: 0, left: width - bubble, bottom: below, right: 0))
    // The end of the line belongs to the last paragraph, whatever that is.
    let last = message.length > 0 ? message.attribute(.paragraphStyle, at: message.length - 1, effectiveRange: nil) : nil
    message.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: size)]))
    if let last { message.addAttribute(.paragraphStyle, value: last, range: NSRange(location: message.length - 1, length: 1)) }
    let all = NSRange(location: 0, length: message.length)
    message.enumerateAttribute(.paragraphStyle, in: all) { value, range, _ in
      guard let own = (value as? NSParagraphStyle ?? style).mutableCopy() as? NSMutableParagraphStyle else { return }
      own.textBlocks = [box] + own.textBlocks
      if own.lineBreakMode != .byTruncatingMiddle { own.lineBreakMode = style.lineBreakMode }
      message.addAttribute(.paragraphStyle, value: own, range: range)
    }
    return message
  }

  /// As in T3, a plan this long shows its first lines until it is opened.
  static func isLong(plan: String) -> Bool { plan.count > 900 || plan.split(separator: "\n", omittingEmptySubsequences: false).count > 20 }

  private func plan(_ entry: Entry, isOpen: Bool) -> NSMutableAttributedString {
    let whole = entry.content.text
    let isLong = Self.isLong(plan: whole) && !entry.isStreaming
    let text = Self.said(Markdown(size: size).render(isLong && !isOpen ? Self.beginning(ofPlan: whole) : whole))
    if isLong { text.append(link(isOpen ? "Show Less" : "Show Whole Plan", .init(.toggle, entry.id), chevron: isOpen ? "chevron.up" : "chevron.down")) }
    if entry.planId != nil, !entry.isStreaming {
      let buttons = NSMutableAttributedString()
      buttons.append(button("Implement", .init(.implement, entry.id)))
      buttons.append(button("In a New Thread", .init(.implementElsewhere, entry.id), isMain: false))
      buttons.append(button("Copy", .init(.copy, entry.id), isMain: false))
      buttons.append(button("Save…", .init(.savePlan, entry.id), isMain: false))
      buttons.append(NSAttributedString(string: "\n"))
      let style = NSMutableParagraphStyle()
      style.paragraphSpacingBefore = 6
      buttons.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: buttons.length))
      buttons.deleteCharacters(in: NSRange(location: 0, length: 1))
      text.append(buttons)
    }
    let box = RoundedBlock(fill: .quaternarySystemFill, radius: 14, padding: NSSize(width: 18, height: 14))
    text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
      guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
      style.textBlocks = [box] + style.textBlocks
      text.addAttribute(.paragraphStyle, value: style, range: range)
    }
    return text
  }

  /// Ten lines, without half a code block at the end.
  static func beginning(ofPlan plan: String) -> String {
    var lines = plan.split(separator: "\n", omittingEmptySubsequences: false).prefix(10).map(String.init)
    if let last = lines.last, last.count > 300 { lines[lines.count - 1] = last.prefix(300) + "…" }
    if lines.count(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }) % 2 == 1 { lines.append("```") }
    return lines.joined(separator: "\n")
  }

  private func line(_ text: String, symbol: String, color: NSColor) -> NSMutableAttributedString {
    let out = row(symbol: symbol, color: color)
    out.append(NSAttributedString(string: text + "\n", attributes: [.font: NSFont.systemFont(ofSize: small), .foregroundColor: color]))
    let style = NSMutableParagraphStyle()
    style.setParagraphStyle(rowStyle)
    style.lineBreakMode = .byWordWrapping
    out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
    return out
  }

  // MARK: Work

  private static let agentsShown = 3

  private func work(_ stretch: Stretch, _ opened: [String: String], _ pictures: [String: NSImage]) -> NSMutableAttributedString {
    let out = NSMutableAttributedString()
    if let fold = stretch.fold {
      let isOpen = opened[stretch.id] != nil
      out.append(link(fold, .init(.toggle, stretch.id), chevron: isOpen ? "chevron.down" : "chevron.right"))
      if !isOpen { return out }
    }
    for row in stretch.rows {
      switch row {
      case .steps(let entries):
        if entries.count == 1 { append(entries[0], opened, to: out) } else { group(entries, opened, to: out) }
        out.append(looked(entries, pictures))
      case .agents(let entries):
        let id = "agents:\(entries[0].id)"
        let isLong = entries.count > Self.agentsShown + 1
        let isOpen = opened[id] != nil || !isLong
        for entry in isOpen ? entries : Array(entries.prefix(Self.agentsShown)) { append(entry, opened, to: out) }
        if isLong { out.append(step(isOpen ? "chevron.up" : "ellipsis", isOpen ? "Show fewer agents" : "\(entries.count - Self.agentsShown) more agents", action: .init(.toggle, id))) }
      case .other(let entry): append(entry, opened, to: out)
      }
    }
    return out
  }

  /// Several steps in one line, and under it each of them when it is open.
  private func group(_ entries: [Entry], _ opened: [String: String], to out: NSMutableAttributedString) {
    let id = Self.group(entries)
    let steps = entries.compactMap(\.work)
    out.append(step(Self.symbol(Work.symbol(steps)), Work.summary(steps), failed: steps.last { $0.action != .thought }?.failed == true, action: .init(.toggle, id)))
    if opened[id] != nil { for entry in entries { append(entry, opened, indent: 24, to: out) } }
  }

  private static func said(_ text: NSMutableAttributedString) -> NSMutableAttributedString {
    text.addAttribute(.said, value: true, range: NSRange(location: 0, length: text.length))
    return text
  }

  /// A group keeps its name while steps are added to it.
  static func group(_ entries: [Entry]) -> String { "group:\(entries.first?.id ?? "")" }

  /// What an agent looked at, small.
  private func looked(_ entries: [Entry], _ pictures: [String: NSImage]) -> NSAttributedString {
    let out = NSMutableAttributedString()
    var seen: Set<String> = []
    for path in entries.compactMap({ $0.work?.image }) where seen.insert(path).inserted {
      guard let image = pictures["file:\(path)"] else { continue }
      let drawn = Self.picture(image, name: (path as NSString).lastPathComponent, within: NSSize(width: 240, height: 160))
      drawn.addAttribute(.link, value: TranscriptAction(.picture, "file:\(path)").url, range: NSRange(location: 0, length: drawn.length))
      if out.length > 0 { out.append(NSAttributedString(string: "  ")) }
      out.append(drawn)
    }
    guard out.length > 0 else { return out }
    out.append(NSAttributedString(string: "\n"))
    let style = NSMutableParagraphStyle()
    style.paragraphSpacing = 8
    style.lineSpacing = 6
    out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
    return out
  }

  static func symbol(_ symbol: Work.Symbol) -> String {
    switch symbol {
    case .thought: "brain"
    case .command: "terminal"
    case .edit: "square.and.pencil"
    case .read: "eye"
    case .search: "magnifyingglass"
    case .web: "globe"
    case .browser: "macwindow"
    case .device: "iphone"
    case .pullRequest: "arrow.triangle.pull"
    case .t3: "bubble.left.and.bubble.right"
    case .code: "curlybraces"
    case .computer: "desktopcomputer"
    case .tool: "wrench.and.screwdriver"
    case .mixed: "hammer"
    }
  }

  private func append(_ entry: Entry, _ opened: [String: String], indent: Double = 0, to out: NSMutableAttributedString) {
    switch entry.content {
    case .subagent(let title, let threadId):
      out.append(step("person.2", title, state: entry.stateName, failed: entry.failed, isRunning: entry.isRunning, action: threadId.map { .init(.thread, $0) }))
    case .steps(let steps):
      // One line for each time the list changed, which opens to all of it.
      let now = steps.first { $0.state.rawValue == "running" } ?? steps.first { $0.state.rawValue == "pending" }
      let done = steps.count { $0.state.rawValue == "completed" }
      out.append(step("checklist", "Tasks \(done)/\(steps.count)" + (now.map { " · \($0.text)" } ?? ""), action: .init(.toggle, entry.id)))
      guard opened[entry.id] != nil else { return }
      for item in steps {
        let symbol = ["completed": "checkmark.circle", "running": "circle.dotted"][item.state.rawValue] ?? "circle"
        out.append(step(symbol, item.text, indent: 24))
      }
    case .assistant(let text):
      if out.length > 0 { out.append(gap) }
      out.append(Self.said(Markdown(size: size).render(text)))
      out.append(gap)
    case .notice(let text): out.append(line(text, symbol: entry.isCompaction ? "arrow.down.right.and.arrow.up.left" : "info.circle", color: .secondaryLabelColor))
    case .unknown(let type): out.append(step("questionmark.square.dashed", type.replacing("_", with: " ").capitalized))
    default:
      guard let work = entry.work else { return }
      let detail = opened[entry.id]
      let isThought = work.action == .thought
      let counts: (Int, Int)? = if case .fileChange(let files) = entry.content { files.reduce(into: (0, 0)) { $0.0 += $1.added; $0.1 += $1.removed } } else { nil }
      let label = isThought && detail != nil ? "Thought" : Work.short(work.label, in: folder)
      out.append(step(
        Self.symbol(work.symbol), label, failed: work.failed, isRunning: entry.isRunning, counts: counts.flatMap { $0 == (0, 0) ? nil : $0 }, indent: indent,
        help: entry.startedAt?.formatted(date: .omitted, time: .shortened), action: .init(.toggle, entry.id)))
      guard let detail else { return }
      if isThought {
        let text = detail.count > entry.content.text.count ? detail : entry.content.text
        let thought = Markdown(size: small, color: .secondaryLabelColor).render(text)
        thought.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: thought.length)) { value, range, _ in
          guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle, style.textBlocks.isEmpty else { return }
          style.firstLineHeadIndent += indent + 24
          style.headIndent += indent + 24
          thought.addAttribute(.paragraphStyle, value: style, range: range)
        }
        out.append(thought)
      } else if case .command(let command, _, _) = entry.content {
        out.append(box([command, detail.isEmpty ? "…" : String(detail.suffix(20_000))].joined(separator: "\n\n"), indent: indent + 24))
      } else {
        out.append(box(detail.isEmpty ? "…" : String(detail.prefix(20_000)), indent: indent + 24, isDiff: work.action == .edit))
      }
    }
  }

  private var rowStyle: NSParagraphStyle { rowStyle() }

  private func rowStyle(indent: Double = 0) -> NSParagraphStyle {
    let style = NSMutableParagraphStyle()
    style.firstLineHeadIndent = indent
    style.headIndent = indent + 24
    style.tabStops = [NSTextTab(textAlignment: .left, location: indent + 24)]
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
    _ symbol: String, _ text: String, state: String? = nil, failed: Bool = false, isRunning: Bool = false, counts: (Int, Int)? = nil, indent: Double = 0,
    help: String? = nil, action: TranscriptAction? = nil
  ) -> NSAttributedString {
    // That a step failed is for the agent to deal with, so only its symbol says so.
    let out = row(symbol: symbol, color: failed ? .systemRed : .secondaryLabelColor)
    let one = text.split(whereSeparator: \.isNewline).joined(separator: " ")
    out.append(NSAttributedString(string: String(one.prefix(300)), attributes: [
      .font: NSFont.systemFont(ofSize: small), .foregroundColor: isRunning ? NSColor.labelColor : .secondaryLabelColor,
    ]))
    if let counts { out.append(self.counts(counts.0, counts.1)) }
    if let state { out.append(NSAttributedString(string: "\u{2002}" + state, attributes: [.font: NSFont.systemFont(ofSize: small), .foregroundColor: failed ? NSColor.systemRed : .tertiaryLabelColor])) }
    out.append(NSAttributedString(string: "\n"))
    let all = NSRange(location: 0, length: out.length), line = NSRange(location: 0, length: out.length - 1)
    out.addAttribute(.paragraphStyle, value: rowStyle(indent: indent), range: all)
    if let action { out.addAttribute(.link, value: action.url, range: line) }
    let hint = [failed ? "Failed" : nil, help].compactMap { $0 }.joined(separator: " · ")
    if !hint.isEmpty { out.addAttribute(.toolTip, value: hint, range: line) }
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

  private func box(_ text: String, indent: Double, isDiff: Bool = false) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.lineSpacing = 3
    style.textBlocks = [Markdown.codeBlock(indent: indent)]
    let out = NSMutableAttributedString(string: text.trimmingCharacters(in: .newlines) + "\n", attributes: [
      .font: Markdown.code(size: size), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
    ])
    out.addAttribute(.codeToCopy, value: text.trimmingCharacters(in: .newlines), range: NSRange(location: 0, length: out.length))
    guard isDiff else { return out }
    let whole = out.string as NSString
    whole.enumerateSubstrings(in: NSRange(location: 0, length: whole.length), options: .byLines) { line, range, _, _ in
      guard let line, !line.hasPrefix("+++"), !line.hasPrefix("---") else { return }
      if line.hasPrefix("+") { out.addAttribute(.foregroundColor, value: NSColor.systemGreen, range: range) }
      if line.hasPrefix("-") { out.addAttribute(.foregroundColor, value: NSColor.systemRed, range: range) }
    }
    return out
  }

  private func counts(_ added: Int, _ removed: Int) -> NSAttributedString {
    let font = NSFont.monospacedDigitSystemFont(ofSize: small, weight: .regular)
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
      attributes: [.font: NSFont.systemFont(ofSize: small, weight: .semibold), .foregroundColor: NSColor.labelColor])
    out.append(counts(files.reduce(0) { $0 + $1.added }, files.reduce(0) { $0 + $1.removed }))
    if let turn {
      out.append(NSAttributedString(string: "    "))
      out.append(NSAttributedString(string: "Open Diff", attributes: [
        .font: NSFont.systemFont(ofSize: small), .foregroundColor: NSColor.linkColor, .link: TranscriptAction(.diff, "\(turn)").url,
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

  private struct Symbol: Hashable { let name: String, color: NSColor, size: Double }
  /// Making one takes longer than drawing the line it is in, and there are several under each message.
  private static var symbols: [Symbol: NSImage] = [:]

  private static func image(_ symbol: Symbol) -> NSImage? {
    if let made = symbols[symbol] { return made }
    let configuration = NSImage.SymbolConfiguration(pointSize: symbol.size, weight: .regular).applying(.init(hierarchicalColor: symbol.color))
    let made = NSImage(systemSymbolName: symbol.name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    symbols[symbol] = made
    return made
  }

  static func symbol(_ name: String, color: NSColor, size: Double = 13) -> NSAttributedString {
    let attachment = NSTextAttachment()
    if let image = image(Symbol(name: name, color: color, size: size)) {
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
