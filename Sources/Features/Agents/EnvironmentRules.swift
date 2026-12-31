import Foundation
import T3Kit

/// A variable a provider starts with. A secret one arrives without its value.
struct Variable: Equatable, Identifiable {
  var name: String
  var value: JSON
  var sensitive: Bool
  /// The machine holds a value it doesn't send.
  var redacted = false
  var id: String { name }

  init(name: String, value: String, sensitive: Bool, redacted: Bool = false) {
    self.name = name
    self.value = .string(value)
    self.sensitive = sensitive
    self.redacted = redacted
  }

  init?(_ json: JSON) {
    guard let name = json["name"]?.string else { return nil }
    self.name = name
    value = json["value"] ?? ""
    sensitive = json["sensitive"]?.bool ?? false
    redacted = json["valueRedacted"]?.bool == true
  }

  var json: JSON {
    let fields: JSON = ["name": .string(name), "value": value, "sensitive": .bool(sensitive)]
    return redacted ? fields.with("valueRedacted", true) : fields
  }

  /// The value is kept by a secret provider such as 1Password; this names where.
  var reference: String? { value["reference"]?.string }

  static func list(_ instance: JSON) -> [Variable] { (instance["environment"]?.array ?? []).compactMap(Variable.init) }
}

enum Variables {
  enum Issue: Error, Equatable {
    case name, duplicate, field, managed, changed

    var text: String {
      switch self {
      case .name: "Use letters, numbers, and underscores for the name, and don't start with a number."
      case .duplicate: "This provider already has a variable with that name."
      case .field: "This variable has its own field under Setup. Set it there."
      case .managed: "Your organization manages this variable."
      case .changed: "This variable was removed on another device."
      }
    }
  }

  static func isName(_ name: String) -> Bool { name.wholeMatch(of: /[a-zA-Z_][a-zA-Z0-9_]*/) != nil && name.count <= 128 }

  /// The list with one variable added or changed. A nil value keeps the stored one.
  static func edit(
    _ list: [Variable], original: String?, name: String, value: String?, sensitive: Bool,
    fieldNames: Set<String> = [], managedNames: Set<String> = []
  ) -> Result<[Variable], Issue> {
    var index: Int?
    if let original {
      guard let found = list.firstIndex(where: { $0.name == original }) else { return .failure(.changed) }
      index = found
      // A stored secret keeps its name and lock until it is replaced.
      if list[found].redacted, value == nil { return .success(list) }
    }
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !isName(name) { return .failure(.name) }
    if list.enumerated().contains(where: { $0.offset != index && $0.element.name == name }) { return .failure(.duplicate) }
    if fieldNames.contains(name) { return .failure(.field) }
    if managedNames.contains(name) { return .failure(.managed) }
    var next = list
    var variable = index.map { list[$0] } ?? Variable(name: name, value: "", sensitive: sensitive)
    variable.name = name
    variable.sensitive = sensitive
    if let value {
      variable.value = .string(value)
      variable.redacted = false
    }
    if let index { next[index] = variable } else { next.append(variable) }
    return .success(next)
  }

  /// A kind's own sign-in key, written as a secret variable. Empty removes it.
  static func settingKey(_ list: [Variable], name: String, to value: String) -> [Variable] {
    let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    var next = list.filter { $0.name != name }
    if !value.isEmpty { next.append(Variable(name: name, value: value, sensitive: true)) }
    return next
  }

  static func instance(_ instance: JSON, with list: [Variable]) -> JSON {
    let named = list.filter { !$0.name.isEmpty }
    return instance.with("environment", named.isEmpty ? nil : .array(named.map(\.json)))
  }
}
