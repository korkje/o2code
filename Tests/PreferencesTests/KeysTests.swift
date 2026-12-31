import AppKit
import T3Kit
import Testing

@testable import Preferences

/// The cases of T3's KeybindingsSettings.logic.test.ts, with the keys of a Mac.
struct KeysTests {
  private func rule(_ command: String, _ keys: String, when: String = "") throws -> JSON {
    let chord = try #require(Chord(parsing: keys))
    var rule: [String: JSON] = [
      "command": .string(command),
      "shortcut": [
        "key": .string(chord.key), "modKey": .bool(chord.mod), "metaKey": .bool(chord.meta), "ctrlKey": .bool(chord.ctrl),
        "altKey": .bool(chord.alt), "shiftKey": .bool(chord.shift),
      ],
    ]
    if !when.isEmpty { rule["whenAst"] = node(try #require(When(parsing: when))) }
    return .object(rule)
  }

  private func node(_ when: When) -> JSON {
    switch when {
    case .name(let name): ["type": "identifier", "name": .string(name)]
    case .not(let inner): ["type": "not", "node": node(inner)]
    case .and(let left, let right): ["type": "and", "left": node(left), "right": node(right)]
    case .or(let left, let right): ["type": "or", "left": node(left), "right": node(right)]
    }
  }

  @Test func findsAShortcutByTheKeysItsRowShows() throws {
    let rows = Keys.rows([try rule("commandPalette.toggle", "mod+k"), try rule("chat.new", "mod+shift+o")])
    #expect(Keys.search(rows, "cmd+k").map(\.command) == ["commandPalette.toggle"])
    #expect(Keys.search(rows, "⇧⌘O").map(\.command) == ["chat.new"])
    #expect(Keys.search(rows, "command shift o").map(\.command) == ["chat.new"])
  }

  @Test func findsDisabledAndNeverBoundShortcutsAsUnassigned() throws {
    let rows = Keys.rows([try rule("commandPalette.toggle", "mod+k", when: "false"), try rule("chat.new", "mod+shift+o")])
    let unassigned = Keys.search(rows, "unassigned")
    #expect(unassigned.map(\.command).contains("commandPalette.toggle"))
    #expect(unassigned.contains { $0.chord == nil })
    #expect(!unassigned.map(\.command).contains("chat.new"))
  }

  @Test func findsShortcutsWithoutAConditionAsAlways() throws {
    let rows = Keys.rows([try rule("commandPalette.toggle", "mod+k"), try rule("chat.new", "mod+shift+o", when: "terminalFocus")])
    let always = Keys.search(rows, "always").map(\.command)
    #expect(always.contains("commandPalette.toggle"))
    #expect(!always.contains("chat.new"))
  }

  @Test func writesShortcutsAndConditionsAsT3Does() throws {
    #expect(Chord(key: " ", mod: true, alt: true).value == "mod+alt+space")
    #expect(Chord(parsing: "mod++")?.key == "+")
    #expect(Chord(parsing: "mod+") == nil)
    #expect(When(parsing: "editorFocus && !terminalFocus")?.expression == "editorFocus && !terminalFocus")
    #expect(
      When(parsing: "editorFocus && (!terminalFocus || modelPickerOpen)")
        == .and(.name("editorFocus"), .or(.not(.name("terminalFocus")), .name("modelPickerOpen"))))
    #expect(When(parsing: "!(terminalFocus || modelPickerOpen)") == .not(.or(.name("terminalFocus"), .name("modelPickerOpen"))))
    #expect(When(parsing: "editorFocus &&") == nil)
  }

  @Test func reportsConflictsInTheSameContext() throws {
    let rows = Keys.rows([
      try rule("chat.new", "mod+n", when: "!terminalFocus"), try rule("chat.newLocal", "mod+n", when: "!terminalFocus"),
    ])
    let new = try #require(rows.first { $0.command == "chat.new" })
    let chord = try #require(new.chord)
    #expect(Keys.conflicts(chord, when: new.when, with: rows, except: new.id) == ["Chat: New Local"])
    #expect(Keys.conflicts(chord, when: "", with: rows, except: new.id) == ["Chat: New Local"])
    #expect(Keys.conflicts(chord, when: "false", with: rows, except: new.id) == [])
  }

  @Test func savingReplacesTheOldBinding() throws {
    let row = KeyRow(command: "diff.toggle", chord: Chord(key: "d", mod: true), when: "!terminalFocus")
    let call = KeyDraft.upsert("diff.toggle", chord: Chord(key: "y", mod: true, shift: true), when: "!terminalFocus", replacing: row)
    #expect(call.0 == "server.upsertKeybinding")
    #expect(
      call.1 == [
        "command": "diff.toggle", "key": "mod+shift+y", "when": "!terminalFocus",
        "replace": ["command": "diff.toggle", "key": "mod+d", "when": "!terminalFocus"],
      ])
  }

  @Test func aDefaultIsKeptAwayAndAnOwnOneRemoved() throws {
    let standard = KeyRow(command: "diff.toggle", chord: Chord(key: "d", mod: true), when: "!terminalFocus")
    let kept = try #require(KeyDraft.unassign(standard))
    #expect(kept.0 == "server.upsertKeybinding")
    #expect(kept.1["when"] == "false")
    let own = KeyRow(command: "script.test.run", chord: Chord(key: "t", mod: true), source: .project)
    let removed = try #require(KeyDraft.unassign(own))
    #expect(removed.0 == "server.removeKeybinding")
    #expect(removed.1 == ["command": "script.test.run", "key": "mod+t"])
    #expect(KeyDraft.unassign(KeyRow(command: "chat.new")) == nil)
  }

  /// Key codes are places on the keyboard: 40 is K, 19 is 2, 35 is P and 126 is up.
  @Test(arguments: [(UInt16(40), "mod+shift+k"), (19, "mod+shift+2"), (35, "mod+shift+p"), (126, "mod+shift+arrowup")])
  func recordsAPressByItsKey(code: UInt16, expected: String) throws {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0, windowNumber: 0, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
    #expect(Chord(event)?.value == expected)
  }

  @Test func namesCommandsAsT3Does() {
    #expect(Keys.label("terminal.splitVertical") == "Terminal: Split Vertical")
    #expect(Keys.label("script.run-tests.run") == "Run Script: Run Tests")
  }
}
