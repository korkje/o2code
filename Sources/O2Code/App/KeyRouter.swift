import AppKit
import O2Core
import T3Kit

/// Runs the app's commands from the shortcuts set in T3 Code. They depend on where the keyboard is,
/// which menu shortcuts can't, so key presses are looked at before the menu gets them.
final class KeyRouter {
  private let model: AppModel
  private let window: NSWindow

  init(model: AppModel, window: NSWindow) {
    self.model = model
    self.window = window
  }

  /// The shortcuts of this Mac's server count, since that is where a person sets them.
  static func rules(_ model: AppModel) -> KeyRules {
    (model.localServer.flatMap { $0.keyRules.isEmpty ? nil : $0 } ?? model.server ?? model.servers.first)?.keyRules ?? KeyRules()
  }

  /// True when the press is dealt with.
  func handles(_ event: NSEvent) -> Bool {
    guard event.window === window, window.attachedSheet == nil else { return false }
    if (window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return false }
    if QuestionKeys.handles(event, isWriting: holds("editableFocus"), isInMessageBox: holds("composerFocus")) { return true }
    // The character counts, since it is on another key in many languages.
    if event.characters == "/", event.modifierFlags.isDisjoint(with: [.command, .option, .control]), model.destination == .settings, !holds("editableFocus") {
      model.settingsSearchRequest += 1
      return true
    }
    let presses = Self.presses(event)
    let rules = Choices.shared.sendNeedsCommand(model.draft) ? Self.rules(model).withCommandReturnFree : Self.rules(model)
    guard rules.knows(presses) else { return false }
    if let id = rules.command(for: presses, where: holds) {
      guard let command = Extensions.app.commands.first(where: { $0.id == id }), command.isAvailable(model) else {
        // Without a tab to close, ⌘W closes the window as everywhere on the Mac.
        if id == "rightPanel.close" { window.performClose(nil) }
        return id == "rightPanel.close"
      }
      command.run(model)
      return true
    }
    // The shortcut means nothing here, so the menu item that carries it must not run either.
    guard event.modifierFlags.contains(.command), Extensions.app.commands.contains(where: { rules.keys(for: $0.id).contains(where: presses.contains) }) else { return false }
    if !window.performKeyEquivalent(with: event) { window.firstResponder?.keyDown(with: event) }
    return true
  }

  private func holds(_ name: String) -> Bool {
    /// Whether the keyboard is in a part of the app, or in a field inside it.
    func isIn(_ part: String) -> Bool {
      var view = window.firstResponder as? NSView
      while let here = view {
        if String(reflecting: type(of: here)).hasPrefix(part + ".") { return true }
        view = here.superview
      }
      return false
    }
    let isWriting = (window.firstResponder as? NSTextView)?.isEditable == true
    switch name {
    case "terminalFocus": return isIn("Terminal")
    case "composerFocus": return isIn("Composer")
    case "previewFocus": return isIn("Browser")
    case "editableFocus": return isWriting || isIn("Terminal")
    case "composerEmpty": return model.draft.isEmpty && model.contexts.isEmpty
    case "terminalOpen": return model.showsTerminal
    case "rightPanelOpen": return model.showsInspector
    case "previewOpen": return model.showsInspector && model.panels.selected?.kind == .browser
    case "usagePageOpen": return model.destination == .page(.usage) && !isWriting
    case "draftThreadRoute": if case .newThread = model.destination { return true } else { return false }
    case "turnRunning": return model.openThread?.detail.activeRun != nil
    default: return false
    }
  }

  private static let named: [Int: String] = [
    36: "enter", 76: "enter", 48: "tab", 49: " ", 51: "backspace", 53: "escape", 117: "delete", 115: "home", 119: "end", 116: "pageup", 121: "pagedown",
    123: "arrowleft", 124: "arrowright", 125: "arrowdown", 126: "arrowup", 122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9",
    109: "f10", 103: "f11", 111: "f12",
  ]
  /// What stands on these keys on an American keyboard. T3 names shortcuts by it, and on other
  /// keyboards the same place prints another character.
  private static let places: [Int: String] = [
    50: "`", 42: "\\", 33: "[", 30: "]", 43: ",", 47: ".", 44: "/", 41: ";", 39: "'", 24: "=", 27: "-",
    29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
  ]

  static func presses(_ event: NSEvent) -> [KeyRules.Keys] {
    let flags = event.modifierFlags
    let code = Int(event.keyCode)
    func press(_ key: String, shift: Bool? = nil) -> KeyRules.Keys {
      .init(key, command: flags.contains(.command), control: flags.contains(.control), option: flags.contains(.option), shift: shift ?? flags.contains(.shift))
    }
    if let name = named[code] { return [press(name)] }
    var out: [KeyRules.Keys] = []
    if let key = event.characters(byApplyingModifiers: [])?.lowercased(), !key.isEmpty { out.append(press(key)) }
    if let key = places[code] { out.append(press(key)) }
    // `mod++` means the character itself, however it is typed.
    if flags.contains(.shift), let key = event.characters(byApplyingModifiers: .shift), key.count == 1, !key.first!.isLetter { out.append(press(key, shift: false)) }
    return out
  }
}

extension KeyRules.Keys {
  /// The same keys for a menu item.
  var menuKey: (key: String, modifiers: NSEvent.ModifierFlags)? {
    let special: [String: Int] = [
      "enter": 13, "tab": 9, "escape": 27, "backspace": 8, "delete": 0x7F, "arrowup": NSUpArrowFunctionKey, "arrowdown": NSDownArrowFunctionKey,
      "arrowleft": NSLeftArrowFunctionKey, "arrowright": NSRightArrowFunctionKey, "home": NSHomeFunctionKey, "end": NSEndFunctionKey,
      "pageup": NSPageUpFunctionKey, "pagedown": NSPageDownFunctionKey,
    ]
    var name = key
    if let code = special[key] { name = String(UnicodeScalar(code)!) }
    if key.first == "f", let number = Int(key.dropFirst()), (1...12).contains(number) { name = String(UnicodeScalar(NSF1FunctionKey + number - 1)!) }
    guard name.count == 1 else { return nil }
    var flags: NSEvent.ModifierFlags = []
    if command { flags.insert(.command) }
    if control { flags.insert(.control) }
    if option { flags.insert(.option) }
    if shift { flags.insert(.shift) }
    return (name, flags)
  }
}
