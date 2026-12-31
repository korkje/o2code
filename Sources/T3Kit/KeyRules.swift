import Foundation

/// The keyboard shortcuts a person has set in T3 Code, as the server resolves them. The last rule
/// that fits a key press and its surroundings wins.
public struct KeyRules: Equatable, Sendable {
  public struct Keys: Hashable, Sendable {
    public var key: String
    public var command = false, control = false, option = false, shift = false

    public init(_ key: String, command: Bool = false, control: Bool = false, option: Bool = false, shift: Bool = false) {
      (self.key, self.command, self.control, self.option, self.shift) = (key, command, control, option, shift)
    }
  }

  /// Where a shortcut applies.
  indirect enum When: Equatable, Sendable {
    case name(String), not(When), and(When, When), or(When, When)

    init?(_ json: JSON) {
      switch json["type"]?.string {
      case "identifier": guard let name = json["name"]?.string else { return nil }; self = .name(name)
      case "not": guard let node = json["node"].flatMap(When.init) else { return nil }; self = .not(node)
      case "and", "or":
        guard let left = json["left"].flatMap(When.init), let right = json["right"].flatMap(When.init) else { return nil }
        self = json["type"] == "and" ? .and(left, right) : .or(left, right)
      default: return nil
      }
    }

    /// Nil when it depends on something `value` doesn't know.
    func holds(_ value: (String) -> Bool?) -> Bool? {
      switch self {
      case .name(let name): return value(name)
      case .not(let node): return node.holds(value).map { !$0 }
      case .and(let left, let right):
        let (left, right) = (left.holds(value), right.holds(value))
        if left == false || right == false { return false }
        return left == nil || right == nil ? nil : true
      case .or(let left, let right):
        let (left, right) = (left.holds(value), right.holds(value))
        if left == true || right == true { return true }
        return left == nil || right == nil ? nil : false
      }
    }
  }

  struct Rule: Equatable, Sendable {
    var command: String
    var keys: Keys
    var when: When?
  }

  private(set) var rules: [Rule] = []
  public var isEmpty: Bool { rules.isEmpty }

  public init() {}

  public init(_ json: JSON?) {
    rules = (json?.array ?? []).compactMap { rule in
      guard let command = rule["command"]?.string, let shortcut = rule["shortcut"], let key = shortcut["key"]?.string else { return nil }
      // A condition from a newer server that can't be read must not widen where the shortcut works.
      let when = rule["whenAst"].flatMap { $0.isNull ? nil : $0 }
      if when != nil, when.flatMap(When.init) == nil { return nil }
      func on(_ name: String) -> Bool { shortcut[name]?.bool == true }
      return Rule(
        command: command,
        keys: Keys(key.lowercased(), command: on("modKey") || on("metaKey"), control: on("ctrlKey"), option: on("altKey"), shift: on("shiftKey")),
        when: when.flatMap(When.init))
    }
  }

  /// The rules for when ⌘Return sends: what else it did moves to ⇧⌘Return, as in T3.
  public var withCommandReturnFree: KeyRules {
    var copy = self
    let moved: Set = ["composer.sendAlternate", "composer.sendBackground", "composer.sendAndNextThread"]
    for index in rules.indices where moved.contains(rules[index].command) && rules[index].keys == Keys("enter", command: true) {
      copy.rules[index].keys.shift = true
    }
    return copy
  }

  private static func fixed(_ name: String) -> Bool? { ["isMac": true, "isDesktop": true, "isWeb": false][name] }

  /// What a key press does. `presses` are the names the same press can go by, best first, since a
  /// key prints other characters on other keyboards.
  public func command(for presses: [Keys], where holds: (String) -> Bool) -> String? {
    for keys in presses {
      if let rule = rules.last(where: { $0.keys == keys && $0.when?.holds { Self.fixed($0) ?? holds($0) } != false }) { return rule.command }
    }
    return nil
  }

  /// A press that some rule knows, though perhaps not here.
  public func knows(_ presses: [Keys]) -> Bool { rules.contains { presses.contains($0.keys) } }

  /// The keys that can do a command on a Mac, the last set first.
  public func keys(for command: String) -> [Keys] {
    rules.reversed().filter { rule in
      guard rule.command == command, rule.when?.holds(Self.fixed) != false else { return false }
      // Keys that a later rule took over everywhere don't do it any more.
      return !rules.reversed().prefix { $0 != rule }.contains { $0.keys == rule.keys && $0.when == nil }
    }.map(\.keys)
  }
}
