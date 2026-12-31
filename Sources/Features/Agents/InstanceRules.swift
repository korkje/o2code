import Foundation
import T3Kit

/// One line of the list: a configured provider, or a kind's own slot that nothing configured yet.
struct Row: Identifiable, Equatable {
  let id: String
  var explicit: JSON?
  let driver: String
  var isDefault = false

  /// What a change starts from.
  var instance: JSON { explicit ?? ["driver": .string(driver)] }
  var name: String { Instances.name(instance) }
}

enum Instances {
  /// Kinds that are on until someone turns them off.
  private static let onByDefault: Set = ["codex", "claudeAgent", "acpRegistry"]
  private static let alwaysListed: Set = ["codex", "claudeAgent"]

  /// Every provider T3 lists: by kind in its order, each kind's own slot first.
  static func rows(settings: JSON?, reported: [String]) -> [Row] {
    var byDriver: [String: [Row]] = [:]
    var order: [String] = []
    let configured = settings?["providerInstances"]?.object ?? [:]
    for (id, instance) in configured.sorted(by: { $0.key < $1.key }) {
      let driver = instance["driver"]?.string ?? ""
      if byDriver[driver] == nil { order.append(driver) }
      byDriver[driver, default: []].append(Row(id: id, explicit: instance, driver: driver))
    }
    var rows: [Row] = []
    for driver in Driver.all {
      let slot = driver.id
      // Grok Build's own slot shows only when the server still reports it.
      let hidden = driver.id == "cursor" && !reported.contains(slot)
      if !hidden {
        let explicit = configured[slot]
        let taken = explicit != nil && explicit?["driver"]?.string != driver.id
        if driver.hasDefaultInstance || explicit != nil, !taken,
          alwaysListed.contains(driver.id) || explicit != nil || onByDefault.contains(driver.id)
        {
          rows.append(Row(id: slot, explicit: explicit, driver: driver.id, isDefault: true))
        }
      }
      rows += (byDriver.removeValue(forKey: driver.id) ?? []).filter { $0.id != slot }
    }
    // Kinds this version doesn't know keep their rows, so their providers stay reachable.
    return rows + order.flatMap { byDriver[$0] ?? [] }
  }

  static func name(_ instance: JSON) -> String {
    let driver = instance["driver"]?.string ?? ""
    let own = instance["displayName"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""
    return own.isEmpty ? Driver.named(driver)?.label ?? driver : own
  }

  static func isEnabled(_ instance: JSON) -> Bool {
    let driver = instance["driver"]?.string ?? ""
    let enabled = instance["enabled"]?.bool
    let inConfig = instance["config"]?["enabled"]?.bool
    if driver == "grok" || enabled == false || inConfig == false { return false }
    return enabled ?? inConfig ?? onByDefault.contains(driver)
  }

  /// Older settings can also keep `enabled: false` inside the config, which would still turn it off.
  static func setting(_ instance: JSON, enabled: Bool) -> JSON {
    var next = instance.with("enabled", .bool(enabled))
    if enabled, let config = next["config"], config["enabled"]?.bool == false {
      next = next.with("config", config.with("enabled", true))
    }
    return next
  }

  static func setting(_ instance: JSON, name: String) -> JSON {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return instance.with("displayName", name.isEmpty ? nil : .string(name))
  }

  static func setting(_ instance: JSON, field: Field, to value: String) -> JSON? {
    guard let config = Driver.config(instance["config"], setting: field, to: value) else { return nil }
    return instance.with("config", config.object?.isEmpty == false ? config : nil)
  }

  /// What confirming a removal, or a kind's own reset, asks.
  static func removalPrompt(_ row: Row) -> (question: String, consequence: String) {
    let removed = "Its saved settings, including any custom command, will be removed."
    if !row.isDefault { return ("Remove the \(row.name) provider?", removed) }
    let turnsOff = isEnabled(row.instance) && !isEnabled(["driver": .string(row.driver)])
    return ("Reset the \(row.name) provider to its defaults?", turnsOff ? removed + " It will also be turned off." : removed)
  }

  /// The write that saves a change. Turning off the provider that writes titles resets that choice.
  static func update(
    _ id: String, previous: JSON, next: JSON, textGenerationProvider: String?
  ) -> (patch: JSON, mutation: JSON) {
    let turnsOff = next["enabled"]?.bool == false && isEnabled(previous) && textGenerationProvider == id
    let patch: JSON =
      turnsOff
      ? ["textGenerationModelSelection": [
        "instanceId": "codex", "model": "gpt-6-luna", "options": [["id": "reasoningEffort", "value": "low"]],
      ]]
      : [:]
    return (patch, ["operation": "upsert", "instanceId": .string(id), "instance": next])
  }

  /// The provider that writes titles and commit messages: the chosen one, else the first that can.
  static func textGenerationProvider(chosen: String?, providers: [Provider]) -> String? {
    let usable = providers.filter { $0.json["supportsTextGeneration"]?.bool != false && $0.enabled && $0.isAvailable }
    return usable.first { $0.id == chosen }?.id ?? usable.first?.id
  }

  /// A program the settings name that the machine can't start.
  static func missingProgram(_ provider: Provider?, instance: JSON) -> (title: String, detail: String, install: String?)? {
    guard let provider, !provider.installed, provider.driver != "antigravity" else { return nil }
    let config = instance["config"]
    if provider.driver == "codex", config?["setupMode"]?.string == "managed" { return nil }
    if config?["serverUrl"]?.string?.isEmpty == false { return nil }
    guard let driver = Driver.named(provider.driver), let usual = driver.fields.first(where: { $0.key == "binaryPath" })?.placeholder
    else { return nil }
    let own = config?["binaryPath"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""
    let command = own.isEmpty ? usual : own
    let isUsual = command == usual
    return (
      "Can't start “\(command)”",
      isUsual ? "Install \(driver.label), or enter the full path to it." : "Change the command, or clear it to use “\(usual)”.",
      isUsual ? driver.installCommand : nil)
  }

  /// What showing a provider in Usage reads. Nil for one whose usage can't be read.
  static func usageNote(_ driver: String) -> String? {
    switch driver {
    case "claudeAgent", "grok", "antigravity": "Counts its session history, and uses its sign-in to check limits."
    case "opencode": "Counts its usage history, and uses its Go key to check limits."
    case "cursor": "Gets your usage and limits from Grok Build."
    case "codex", "pi", "muse", "githubCopilot": "Counts its session history on your Usage page."
    default: nil
    }
  }

  // MARK: New providers

  static func slug(_ label: String) -> String {
    let lowered = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let replaced = lowered.replacing(/[^a-z0-9]+/, with: "_")
    let trimmed = replaced.trimmingCharacters(in: ["_"])
    return String(trimmed.prefix(48))
  }

  static func derivedID(driver: String, label: String) -> String {
    let slug = slug(label)
    return slug.isEmpty ? "" : "\(driver)_\(slug)"
  }

  /// An ID that follows the label and isn't taken.
  static func availableID(_ base: (String) -> String, label: String, taken: Set<String>) -> String {
    let first = base(label)
    var id = first
    var number = 2
    while taken.contains(id) {
      let suffix = "_\(number)"
      id = String(first.prefix(64 - suffix.count)) + suffix
      number += 1
    }
    return id
  }

  /// Codex and Claude run before anyone configures them, so theirs are taken even when unnamed.
  static func takenIDs(_ settings: JSON?) -> Set<String> {
    Set(["codex", "claudeAgent"] + (settings?["providerInstances"]?.object?.keys.map { $0 } ?? []))
  }

  static func newID(driver: String, label: String, taken: Set<String>) -> String {
    let fallback = driver == "acpRegistry" ? "acpRegistry_custom" : driver
    let own = Driver.named(driver)?.label
    return availableID(
      { candidate in
        if candidate == own { return fallback }
        let id = derivedID(driver: driver, label: candidate)
        return id.isEmpty ? fallback : id
      }, label: label, taken: taken)
  }

  /// A free name to start from: the kind's own, or "Claude 2" when that one is taken.
  static func defaultName(driver: String, taken: Set<String>) -> String {
    let label = Driver.named(driver)?.label ?? driver
    let id = newID(driver: driver, label: label, taken: taken)
    let suffix = id.dropFirst(driver.count)
    return label + (suffix.hasPrefix("_") ? " " + suffix.dropFirst() : String(suffix))
  }

  static func idProblem(_ id: String, taken: Set<String>) -> String? {
    if id.isEmpty { return "Enter an ID." }
    if id.count > 64 { return "Use 64 characters or fewer for the ID." }
    if id.wholeMatch(of: /[a-zA-Z][a-zA-Z0-9_-]*/) == nil {
      return "Start the ID with a letter, then use only letters, digits, '-', or '_'."
    }
    return taken.contains(id) ? "Another provider already uses the ID \(id). Choose a different one." : nil
  }

  static func newInstance(driver: String, label: String, config: JSON?, chatGPT: Bool = false) -> JSON {
    let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
    if chatGPT {
      return [
        "driver": "codex", "displayName": .string("ChatGPT - \(label)"), "enabled": true,
        "config": ["enabled": true, "setupMode": "managed"],
      ]
    }
    var instance: JSON = ["driver": .string(driver), "enabled": true]
    if !label.isEmpty { instance = instance.with("displayName", .string(label)) }
    // Codex added by name uses its own program, not ChatGPT's runtime.
    let config = driver == "codex" ? (config ?? [:]).with("setupMode", "existing") : config
    if let config, config.object?.isEmpty == false { instance = instance.with("config", config) }
    return instance
  }
}

extension JSON {
  /// An object with one field set, or dropped when the value is nil.
  func with(_ key: String, _ value: JSON?) -> JSON {
    var fields = object ?? [:]
    fields[key] = value
    return .object(fields)
  }
}
