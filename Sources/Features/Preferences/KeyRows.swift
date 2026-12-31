import Foundation
import T3Kit

/// The keys of one shortcut, as T3 stores them. `mod` is ⌘ on a Mac.
struct Chord: Hashable {
  var key: String
  var mod = false
  var meta = false
  var ctrl = false
  var alt = false
  var shift = false

  init(key: String, mod: Bool = false, meta: Bool = false, ctrl: Bool = false, alt: Bool = false, shift: Bool = false) {
    (self.key, self.mod, self.meta, self.ctrl, self.alt, self.shift) = (key, mod, meta, ctrl, alt, shift)
  }

  /// The server's own form.
  init?(_ json: JSON) {
    guard let key = json["key"]?.string else { return nil }
    self.init(
      key: key, mod: json["modKey"]?.bool == true, meta: json["metaKey"]?.bool == true, ctrl: json["ctrlKey"]?.bool == true,
      alt: json["altKey"]?.bool == true, shift: json["shiftKey"]?.bool == true)
  }

  /// Text such as `mod+shift+k`, as in T3's keybindings file.
  init?(parsing text: String) {
    var tokens = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    var empty = 0
    while tokens.last == "" {
      tokens.removeLast()
      empty += 1
    }
    // `mod++` ends in the plus key itself.
    if empty == 2 { tokens.append("+") } else if empty != 0 { return nil }
    guard !tokens.isEmpty, !tokens.contains("") else { return nil }
    var (key, chord): (String?, Chord) = (nil, Chord(key: ""))
    for token in tokens {
      switch token {
      case "cmd", "meta": chord.meta = true
      case "ctrl", "control": chord.ctrl = true
      case "shift": chord.shift = true
      case "alt", "option": chord.alt = true
      case "mod": chord.mod = true
      default:
        guard key == nil else { return nil }
        key = token == "space" ? " " : token == "esc" ? "escape" : token
      }
    }
    guard let key else { return nil }
    chord.key = key
    self = chord
  }

  var value: String {
    let flags = [(mod, "mod"), (meta, "meta"), (ctrl, "ctrl"), (alt, "alt"), (shift, "shift")].filter(\.0).map(\.1)
    return (flags + [key == " " ? "space" : key == "escape" ? "esc" : key]).joined(separator: "+")
  }

  /// The same press on a Mac, where `mod` and ⌘ are one key.
  var pressed: Chord {
    Chord(key: key, meta: mod || meta, ctrl: ctrl, alt: alt, shift: shift)
  }

  /// As the Mac writes it: ⌃⌥⇧⌘K.
  var label: String {
    let flags = [(ctrl, "⌃"), (alt, "⌥"), (shift, "⇧"), (mod || meta, "⌘")].filter(\.0).map(\.1).joined()
    let names = [
      " ": "Space", "escape": "⎋", "enter": "↩", "tab": "⇥", "backspace": "⌫", "delete": "⌦", "arrowup": "↑", "arrowdown": "↓",
      "arrowleft": "←", "arrowright": "→", "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟",
    ]
    return flags + (names[key] ?? key.uppercased())
  }
}

/// When a shortcut applies, such as `!terminalFocus && composerFocus`.
indirect enum When: Hashable {
  case name(String)
  case not(When)
  case and(When, When)
  case or(When, When)

  init?(_ json: JSON) {
    switch json["type"]?.string {
    case "identifier":
      guard let name = json["name"]?.string else { return nil }
      self = .name(name)
    case "not":
      guard let node = json["node"].flatMap(When.init) else { return nil }
      self = .not(node)
    case "and", "or":
      guard let left = json["left"].flatMap(When.init), let right = json["right"].flatMap(When.init) else { return nil }
      self = json["type"]?.string == "and" ? .and(left, right) : .or(left, right)
    default: return nil
    }
  }

  /// Nil when the text is not an expression T3 reads.
  init?(parsing text: String) {
    var tokens: [String] = []
    var rest = Substring(text)
    while let first = rest.first {
      if first.isWhitespace {
        rest.removeFirst()
      } else if let match = rest.prefixMatch(of: /&&|\|\||!|\(|\)|[A-Za-z_][A-Za-z0-9_.\-]*/) {
        tokens.append(String(match.0))
        rest = rest[match.range.upperBound...]
      } else {
        return nil
      }
    }
    var index = 0
    func take(_ token: String) -> Bool {
      guard index < tokens.count, tokens[index] == token else { return false }
      index += 1
      return true
    }
    func unary(_ depth: Int) -> When? {
      guard depth < 64, index < tokens.count else { return nil }
      if take("!") { return unary(depth + 1).map(When.not) }
      if take("(") {
        guard let inner = either(depth + 1), take(")") else { return nil }
        return inner
      }
      guard let first = tokens[index].first, first.isLetter || first == "_" else { return nil }
      index += 1
      return .name(tokens[index - 1])
    }
    func both(_ depth: Int) -> When? {
      guard var node = unary(depth) else { return nil }
      while take("&&") {
        guard let right = unary(depth) else { return nil }
        node = .and(node, right)
      }
      return node
    }
    func either(_ depth: Int) -> When? {
      guard var node = both(depth) else { return nil }
      while take("||") {
        guard let right = both(depth) else { return nil }
        node = .or(node, right)
      }
      return node
    }
    guard let node = either(0), index == tokens.count else { return nil }
    self = node
  }

  var expression: String { text(isInner: false) }

  private func text(isInner: Bool) -> String {
    switch self {
    case .name(let name): return name
    case .not(let node): return "!" + node.text(isInner: true)
    case .and(let left, let right), .or(let left, let right):
      let joined: String
      if case .and = self {
        joined = "\(left.text(isInner: true)) && \(right.text(isInner: true))"
      } else {
        joined = "\(left.text(isInner: true)) || \(right.text(isInner: true))"
      }
      return isInner ? "(\(joined))" : joined
    }
  }

  /// The text as T3 would write it back, or as typed when it is not an expression.
  static func tidy(_ text: String) -> String {
    let text = text.trimmingCharacters(in: .whitespaces)
    return When(parsing: text)?.expression ?? text
  }
}

/// One line of the shortcut list, with T3's rules (KeybindingsSettings.logic.ts).
struct KeyRow: Identifiable, Hashable {
  enum Source: String { case standard = "Default", custom = "Custom", project = "Project" }

  let command: String
  /// Nil for a command without a shortcut.
  var chord: Chord?
  var when = ""
  var source = Source.standard

  var id: String { "\(command)\0\(chord?.value ?? "")\0\(when)" }

  /// Kept with a `false` condition, which is how T3 takes a default away.
  var isUnassigned: Bool {
    chord == nil || (when == "false" && Keys.standard.contains { $0.command == command && $0.chord == chord })
  }

  var shortcutLabel: String { isUnassigned ? "Unassigned" : chord!.label }
  var label: String { Keys.label(command) }
}

enum Keys {
  /// The bindings the server sent, then the commands that have none, in T3's order.
  static func rows(_ rules: [JSON], extra: [String] = []) -> [KeyRow] {
    var rows: [KeyRow] = rules.compactMap { rule in
      guard let command = rule["command"]?.string, let chord = rule["shortcut"].flatMap(Chord.init) else { return nil }
      let when = rule["whenAst"].flatMap(When.init)?.expression ?? ""
      let isStandard = standard.contains { $0.command == command && $0.chord == chord && $0.when == when }
      let source: KeyRow.Source = command.hasPrefix("script.") ? .project : isStandard ? .standard : .custom
      return KeyRow(command: command, chord: chord, when: when, source: source)
    }
    var bound = Set(rows.map(\.command))
    for command in commands + extra where bound.insert(command).inserted {
      rows.append(KeyRow(command: command, source: command.hasPrefix("script.") ? .project : .standard))
    }
    var seen = Set<String>()
    return rows.filter { seen.insert($0.id).inserted }.sorted { (order($0.command), $0.chord?.value ?? "") < (order($1.command), $1.chord?.value ?? "") }
  }

  private static func order(_ command: String) -> String {
    let usage = ["usage.open", "usage.cost", "usage.tokens", "usage.limits", "usage.period.day", "usage.period.week", "usage.period.month", "usage.period.quarter"]
    return usage.firstIndex(of: command).map { "usage.\($0)" } ?? command
  }

  /// What a binding goes back to: its own default, else one of the command's defaults not in use.
  static func standard(for row: KeyRow, among rows: [KeyRow]) -> KeyRow? {
    let own = standard.filter { $0.command == row.command }
    if let same = own.first(where: { $0.chord == row.chord && $0.when == row.when }) { return same }
    if row.when == "false", let same = own.first(where: { $0.chord == row.chord }) { return same }
    let free = own.filter { one in !rows.contains { $0.id != row.id && $0.command == one.command && $0.chord == one.chord && $0.when == one.when } }
    return free.first { $0.when == row.when } ?? free.first
  }

  /// Other commands on the same keys at the same time.
  static func conflicts(_ chord: Chord, when: String, with rows: [KeyRow], except id: String) -> [String] {
    let when = When.tidy(when)
    guard when != "false" else { return [] }
    let found = rows.filter { other in
      guard other.id != id, let theirs = other.chord, theirs.pressed == chord.pressed, other.when != "false" else { return false }
      return when.isEmpty || when == "true" || other.when.isEmpty || other.when == "true" || other.when == when
    }
    return Set(found.map(\.label)).sorted()
  }

  static let groups: [(title: String, prefixes: [String])] = [
    ("Navigation", ["navigation", "sidebar", "workspace", "rightPanel", "threadPanel", "view", "commandPalette", "filePicker", "projectSearch", "editor"]),
    ("Threads", ["thread", "chat", "pullRequest"]), ("Composer", ["composer", "modelPicker"]), ("Terminal", ["terminal"]),
    ("Preview and Diff", ["preview", "diff"]), ("Appearance", ["theme", "appearance", "themeEditor"]), ("Usage", ["usage"]),
    ("Project Scripts", ["script"]),
  ]

  static func group(_ command: String) -> String {
    let prefix = String(command.prefix { $0 != "." })
    return groups.first { $0.prefixes.contains(prefix) }?.title ?? "Other"
  }

  /// Every word of the search must be found in the command, its name, the keys, the condition or the source.
  static func search(_ rows: [KeyRow], _ query: String) -> [KeyRow] {
    let fold = { (text: String) in text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
    let query = fold(query.trimmingCharacters(in: .whitespaces))
    guard !query.isEmpty else { return rows }
    let aliases = [
      "cmd": "meta", "command": "meta", "⌘": "meta", "control": "ctrl", "⌃": "ctrl", "option": "alt", "⌥": "alt", "⇧": "shift",
      "escape": "esc",
    ]
    let words = query.split { $0 == "+" || $0 == " " }.map(String.init)
    return rows.filter { row in
      let text = fold([row.command, row.label, row.shortcutLabel, row.when.isEmpty ? "Always" : row.when, row.source.rawValue].joined(separator: " "))
      if text.contains(query) { return true }
      guard let chord = row.chord, !row.isUnassigned else { return false }
      if query == "+" { return chord.key == "+" }
      // The keys by name: `cmd shift k` and `⌘K` find the same row.
      var tokens = Set(chord.value.split(separator: "+").map(String.init))
      if chord.mod { tokens.insert("meta") }
      if query.count > 1, fold(chord.label).contains(query) { return true }
      return !words.isEmpty && words.allSatisfy { tokens.contains(aliases[$0] ?? $0) }
    }
  }

  private static let labels: [String: String] = [
    "workspace.focusNext": "Focus Next Workspace Area", "workspace.focusPrevious": "Focus Previous Workspace Area",
    "composer.sendAlternate": "Composer: Opposite Queue or Steer Action", "composer.sendBackground": "Composer: Start in Background",
    "composer.sendAndNewThread": "Composer: Send and Start New Thread", "composer.sendAndNextThread": "Composer: Send and Go to Next Thread",
    "composer.dictation": "Composer: Start or Finish Dictation", "thread.steerQueuedMessage": "Queue: Send First Queued Message",
    "thread.editQueuedMessage": "Queue: Edit Last Queued Message", "thread.copyReference": "Copy Link: Right Panel or Thread",
    "thread.recent.next": "Recent Threads: Next", "thread.recent.previous": "Recent Threads: Previous", "thread.toggleRead": "Thread: Toggle Read/Unread",
    "thread.popout": "Thread: Pop Out into Window", "view.reopenClosed": "Reopen Closed Tab", "usage.open": "Usage: Toggle",
    "usage.period.day": "Usage: Period: Past 24h", "usage.period.week": "Usage: Period: 7 days",
    "usage.period.month": "Usage: Period: 30 days", "usage.period.quarter": "Usage: Period: 90 days", "rightPanel.toggleMaximized": "Right Panel: Toggle Maximized",
  ]

  /// T3's name for a command: `terminal.splitVertical` is "Terminal: Split Vertical".
  static func label(_ command: String) -> String {
    if let label = labels[command] { return label }
    let words = { (part: Substring) in
      var out = ""
      for (index, letter) in part.enumerated() {
        if index == 0 { out += letter.uppercased() } else if letter.isUppercase { out += " \(letter)" } else if letter == "-" { out += " " } else { out.append(letter) }
      }
      return out.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
    let parts = command.split(separator: ".")
    if parts.first == "script", parts.count == 3 { return "Run Script: \(words(parts[1]))" }
    return parts.map(words).joined(separator: ": ")
  }

  static let commands: [String] = """
    workspace.focusNext workspace.focusPrevious sidebar.toggle navigation.back navigation.forward terminal.toggle terminal.split \
    terminal.splitVertical terminal.new terminal.close terminal.previous terminal.next rightPanel.toggle rightPanel.new \
    threadPanel.toggle rightPanel.toggleMaximized rightPanel.close view.reopenClosed pullRequest.copyNumber diff.toggle \
    preview.toggle preview.refresh preview.focusUrl preview.zoomIn preview.zoomOut preview.resetZoom preview.find \
    commandPalette.toggle filePicker.toggle projectSearch.toggle usage.open theme.select appearance.cycle themeEditor.toggle \
    composer.stash composer.sendAlternate composer.sendBackground composer.sendAndNewThread composer.sendAndNextThread \
    composer.dictation composer.host composer.cycleHost composer.effort composer.increaseEffort composer.decreaseEffort composer.mode \
    composer.workspace composer.previousWorktree composer.branch chat.new chat.newLocal chat.newWithoutProject chat.find \
    chat.citeSelection editor.openFavorite usage.cost usage.tokens usage.limits usage.period.day usage.period.week \
    usage.period.month usage.period.quarter modelPicker.toggle modelPicker.previousProvider modelPicker.nextProvider thread.stop \
    thread.steerQueuedMessage thread.editQueuedMessage thread.previous thread.next thread.previousTurn thread.nextTurn \
    thread.recent.next thread.recent.previous thread.copyReference thread.toggleRead thread.settle thread.pin thread.popout \
    thread.regenerateTitle thread.undo
    """.split(whereSeparator: \.isWhitespace).map(String.init)
    + (1...9).map { "thread.jump.\($0)" } + (1...9).map { "modelPicker.jump.\($0)" }

  /// T3's own bindings (keybindings.ts), to tell a changed one from them and to go back.
  static let standard: [KeyRow] = {
    var rows: [(String, String, String)] = [
      ("mod+b", "sidebar.toggle", ""), ("f6", "workspace.focusNext", ""), ("shift+f6", "workspace.focusPrevious", ""),
      ("mod+f6", "workspace.focusNext", ""), ("mod+shift+f6", "workspace.focusPrevious", ""), ("mod+[", "navigation.back", "!terminalFocus"),
      ("mod+]", "navigation.forward", "!terminalFocus"), ("mod+j", "terminal.toggle", ""), ("mod+alt+b", "rightPanel.toggle", ""),
      ("mod+alt+e", "rightPanel.toggleMaximized", ""), ("mod+shift+b", "threadPanel.toggle", "!terminalFocus"),
      ("mod+t", "rightPanel.new", "rightPanelOpen && !terminalFocus"), ("mod+d", "terminal.split", "terminalFocus"),
      ("mod+shift+d", "terminal.splitVertical", "terminalFocus"), ("mod+shift+d", "composer.dictation", "!terminalFocus"),
      ("mod+n", "terminal.new", "terminalFocus"), ("mod+w", "terminal.close", "terminalFocus"),
      ("ctrl+alt+[", "terminal.previous", "terminalFocus && !isMac"), ("ctrl+alt+]", "terminal.next", "terminalFocus && !isMac"),
      ("mod+w", "rightPanel.close", "!terminalFocus"), ("mod+shift+t", "view.reopenClosed", ""), ("mod+d", "diff.toggle", "!terminalFocus"),
      ("mod+shift+j", "preview.toggle", ""), ("mod+r", "preview.refresh", "previewFocus"), ("mod+l", "preview.focusUrl", "previewFocus"),
      ("mod+=", "preview.zoomIn", "previewFocus"), ("mod++", "preview.zoomIn", "previewFocus"), ("mod+-", "preview.zoomOut", "previewFocus"),
      ("mod+0", "preview.resetZoom", "previewFocus"), ("mod+f", "preview.find", "previewFocus"),
      ("mod+k", "commandPalette.toggle", "!terminalFocus"), ("mod+p", "filePicker.toggle", "!terminalFocus"),
      ("mod+shift+f", "projectSearch.toggle", "!terminalFocus"), ("mod+u", "usage.open", "!terminalFocus"),
      ("mod+alt+a", "theme.select", "!terminalFocus"), ("mod+alt+shift+a", "appearance.cycle", "!terminalFocus"),
      ("mod+alt+shift+t", "themeEditor.toggle", ""), ("mod+s", "composer.stash", "!terminalFocus"),
      ("escape", "thread.stop", "!terminalFocus && !previewFocus && (!editableFocus || (composerFocus && composerEmpty))"),
      ("mod+shift+enter", "thread.steerQueuedMessage", "!terminalFocus"), ("alt+arrowup", "thread.editQueuedMessage", "composerFocus"),
      ("mod+enter", "composer.sendAlternate", "composerFocus && turnRunning"),
      ("mod+enter", "composer.sendBackground", "composerFocus && draftThreadRoute"),
      ("mod+alt+enter", "composer.sendBackground", "composerFocus && draftThreadRoute"),
      ("mod+alt+enter", "composer.sendAndNewThread", "composerFocus && !draftThreadRoute"),
      ("mod+enter", "composer.sendAndNextThread", "composerFocus && !draftThreadRoute && !turnRunning"),
      ("ctrl+enter", "thread.steerQueuedMessage", "!terminalFocus && (!editableFocus || composerFocus) && (isMac || !composerFocus || composerEmpty)"),
      ("mod+n", "chat.new", "!terminalFocus"), ("mod+shift+o", "chat.new", "!terminalFocus"), ("mod+shift+n", "chat.newLocal", "!terminalFocus"),
      ("mod+alt+n", "chat.newWithoutProject", "!terminalFocus"), ("mod+f", "chat.find", "!terminalFocus && !previewFocus"),
      ("mod+shift+m", "modelPicker.toggle", "!terminalFocus"), ("mod+shift+h", "composer.host", "!terminalFocus"),
      ("mod+shift+e", "composer.effort", "!terminalFocus"),
      ("ctrl+shift+,", "composer.decreaseEffort", "!terminalFocus && !previewFocus && (!editableFocus || composerFocus)"),
      ("ctrl+shift+.", "composer.increaseEffort", "!terminalFocus && !previewFocus && (!editableFocus || composerFocus)"),
      ("mod+shift+a", "composer.mode", "!terminalFocus"), ("mod+shift+x", "composer.workspace", "!terminalFocus"),
      ("mod+shift+g", "composer.branch", "!terminalFocus"), ("mod+shift+l", "composer.previousWorktree", "!terminalFocus"),
      ("mod+shift+k", "pullRequest.copyNumber", "!terminalFocus"),
      ("mod+shift+arrowup", "modelPicker.previousProvider", "modelPickerOpen"),
      ("mod+shift+arrowdown", "modelPicker.nextProvider", "modelPickerOpen"), ("mod+o", "editor.openFavorite", ""),
      ("mod+shift+[", "thread.previous", ""), ("mod+shift+]", "thread.next", ""), ("cmd+shift+[", "terminal.previous", "terminalFocus && isMac"),
      ("cmd+shift+]", "terminal.next", "terminalFocus && isMac"), ("ctrl+tab", "thread.next", "isDesktop"),
      ("ctrl+shift+tab", "thread.previous", "isDesktop"), ("mod+shift+c", "thread.copyReference", "!terminalFocus"),
      ("mod+shift+s", "thread.settle", "!terminalFocus"), ("mod+shift+p", "thread.pin", "!terminalFocus"),
      ("mod+z", "thread.undo", "!terminalFocus && !editableFocus"),
    ]
    rows += (1...9).map { ("mod+\($0)", "thread.jump.\($0)", "!modelPickerOpen && isDesktop") }
    rows += (1...9).map { ("mod+\($0)", "modelPicker.jump.\($0)", "modelPickerOpen && isDesktop") }
    rows += [
      ("c", "usage.cost", "usagePageOpen"), ("t", "usage.tokens", "usagePageOpen"), ("l", "usage.limits", "usagePageOpen"),
      ("mod+shift+1", "usage.period.day", "usagePageOpen"), ("mod+shift+2", "usage.period.week", "usagePageOpen"),
      ("mod+shift+3", "usage.period.month", "usagePageOpen && !isMac"), ("mod+shift+4", "usage.period.quarter", "usagePageOpen && !isMac"),
      ("mod+alt+3", "usage.period.month", "usagePageOpen && isMac"), ("mod+alt+4", "usage.period.quarter", "usagePageOpen && isMac"),
    ]
    return rows.map { key, command, when in KeyRow(command: command, chord: Chord(parsing: key), when: When.tidy(when)) }
  }()
}
